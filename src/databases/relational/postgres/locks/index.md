# Блокировки в PostgreSQL

Благодаря [MVCC](../mvcc/index.md) чтение и запись друг друга не блокируют, поэтому в обычной работе блокировки
незаметны. Заметными они становятся в трёх случаях: DDL на живой таблице, конкурентное изменение одних и тех же
строк и deadlock. Текст сверен с документацией PostgreSQL 19 (актуальная с 19 ноября 2026), примеры выполнены на
18.6.

## Блокировки таблиц

Режимов восемь. Слово ROW в названиях — историческое: все они табличные и отличаются только тем, с чем конфликтуют.

| Режим | Кто берёт |
|---|---|
| `ACCESS SHARE` | `SELECT` |
| `ROW SHARE` | `SELECT ... FOR UPDATE / FOR SHARE` |
| `ROW EXCLUSIVE` | `INSERT`, `UPDATE`, `DELETE`, `MERGE` |
| `SHARE UPDATE EXCLUSIVE` | `VACUUM`, `ANALYZE`, `CREATE INDEX CONCURRENTLY`, `REINDEX CONCURRENTLY`, `VALIDATE CONSTRAINT`, `ALTER TABLE ... SET (fillfactor, autovacuum_*)`, `SET STATISTICS` |
| `SHARE` | `CREATE INDEX` без `CONCURRENTLY` |
| `SHARE ROW EXCLUSIVE` | `CREATE TRIGGER`, `ALTER TABLE ... ADD FOREIGN KEY` (на обе таблицы) |
| `EXCLUSIVE` | `REFRESH MATERIALIZED VIEW CONCURRENTLY` |
| `ACCESS EXCLUSIVE` | `DROP TABLE`, `TRUNCATE`, `VACUUM FULL`, `REINDEX`, большинство форм `ALTER TABLE`; режим по умолчанию для `LOCK TABLE` |

Конфликты для частых случаев (× — ждёт; строка — уже идущая операция, колонка — новая):

| Уже идёт ↓ / приходит → | `SELECT` | `INSERT/UPDATE/DELETE` | `CREATE INDEX` | `CREATE INDEX CONCURRENTLY`, `VACUUM` | `ALTER TABLE` (обычный) |
|---|---|---|---|---|---|
| `SELECT` | | | | | × |
| `INSERT/UPDATE/DELETE` | | | × | | × |
| `CREATE INDEX` | | × | | × | × |
| `CREATE INDEX CONCURRENTLY`, `VACUUM` | | | × | × | × |
| `ALTER TABLE` (обычный) | × | × | × | × | × |

Что из неё следует:

- Обычный `SELECT` блокируется только `ACCESS EXCLUSIVE`.
- `CREATE INDEX` без `CONCURRENTLY` останавливает запись на всё время построения.
- Два `VACUUM`, или `VACUUM` и `CREATE INDEX CONCURRENTLY`, на одной таблице одновременно не идут.
- Блокировка держится до конца транзакции, а не оператора. `ALTER TABLE` в середине длинной миграционной транзакции
  держит `ACCESS EXCLUSIVE` до её `COMMIT`.

## Очередь: почему быстрый DDL кладёт сервис

`ALTER TABLE ... ADD COLUMN` с константным `DEFAULT` не переписывает таблицу и выполняется за миллисекунды. Но
сначала ему нужно получить `ACCESS EXCLUSIVE`, а запросы блокировок выстраиваются в очередь: новый запрос ждёт не
только тех, кто держит конфликтующую блокировку, но и тех, кто стоит в очереди перед ним.

Воспроизведение в трёх сессиях: первая держит открытую транзакцию после `SELECT`, вторая запускает `ALTER TABLE`,
третья — обычный `SELECT`:

```text
  pid   |    app    | wait_type | wait_event | blocked_by |                     query
 434939 | psql      | Timeout   | PgSleep    | {}         | BEGIN; SELECT count(*) FROM accounts; SELECT
 434949 | migration | Lock      | relation   | {434939}   | ALTER TABLE accounts ADD COLUMN flag boolean;
 434955 | web       | Lock      | relation   | {434949}   | SELECT * FROM accounts WHERE id = 1;
```

`SELECT` из третьей сессии не конфликтует с первой, но стоит за `ALTER TABLE`. Пока первая транзакция не
завершится, все новые запросы к таблице копятся, соединения в пуле заканчиваются, сервис перестаёт отвечать. В логе
это выглядит так (сообщение появляется после ожидания дольше `deadlock_timeout`, если включён `log_lock_waits` —
по умолчанию включён с PostgreSQL 19):

```text
LOG:  process 434949 still waiting for AccessExclusiveLock on relation 16581 of database 16388 after 1000.065 ms
DETAIL:  Process holding the lock: 434939. Wait queue: 434949, 434955.
STATEMENT:  ALTER TABLE accounts ADD COLUMN flag boolean;
```

Защита — ограничить время ожидания блокировки и повторять попытку:

```sql
BEGIN;
SET LOCAL lock_timeout = '3s';
ALTER TABLE jobs ADD COLUMN attempts int NOT NULL DEFAULT 0;
COMMIT;
```

Если блокировку не удалось получить за 3 секунды, оператор падает с
`ERROR: canceling statement due to lock timeout` (SQLSTATE `55P03`), очередь рассасывается, миграцию запускают
снова. Несколько замечаний:

- `lock_timeout` считается отдельно для каждой попытки получить блокировку и срабатывает только во время ожидания;
  по умолчанию `0` (выключен). В `postgresql.conf` его задавать не рекомендуется — только в сессии миграции или на
  роль.
- Он ограничивает ожидание, а не удержание. Если операция под `ACCESS EXCLUSIVE` долгая сама по себе (перезапись
  таблицы при смене типа колонки, `SET NOT NULL` со сканированием), нужен другой способ.
- Обходные формы: `CREATE INDEX CONCURRENTLY`; ограничения через `NOT VALID` + `VALIDATE CONSTRAINT` (валидация
  берёт только `SHARE UPDATE EXCLUSIVE`); `DETACH PARTITION CONCURRENTLY`. Пошаговые рецепты — в
  [zero-downtime migrations](../../../migrations/zero-downtime/index.md).
- `ADD FOREIGN KEY` берёт `SHARE ROW EXCLUSIVE` на обе таблицы: читать можно, писать нельзя.

## Блокировки строк

| Режим | Кто берёт | Конфликтует с |
|---|---|---|
| `FOR KEY SHARE` | проверка внешнего ключа на родительской строке | `FOR UPDATE` |
| `FOR SHARE` | `SELECT ... FOR SHARE` | `FOR NO KEY UPDATE`, `FOR UPDATE` |
| `FOR NO KEY UPDATE` | `UPDATE`, не меняющий ключевые колонки | `FOR SHARE`, `FOR NO KEY UPDATE`, `FOR UPDATE` |
| `FOR UPDATE` | `DELETE`; `UPDATE` колонок уникального индекса, пригодного для внешнего ключа; `SELECT ... FOR UPDATE` | со всеми |

Практические следствия:

- Обычный `UPDATE` неключевых колонок не мешает вставке дочерних строк, ссылающихся на эту строку. А вот
  `SELECT ... FOR UPDATE` родителя блокирует вставку дочерних строк. Если ключ менять не собираетесь, берите
  `FOR NO KEY UPDATE`.
- Блокировка строки хранится в самой строке (в `xmax`), а не в памяти, поэтому количество не ограничено и
  в `pg_locks` удерживаемые блокировки строк не видны. Ожидающий виден как запрос `ShareLock` на `transactionid`
  той транзакции, которая держит строку. Кто держит конкретные строки, показывает расширение `pgrowlocks`:
  `SELECT * FROM pgrowlocks('accounts')`.
- На Read Committed `SELECT ... FOR UPDATE` защищает от lost update в цикле «прочитал — посчитал — записал».
  Часто достаточно атомарного `UPDATE t SET x = x + 1`.

`NOWAIT` и `SKIP LOCKED` меняют поведение при занятой строке: первый сразу падает с
`ERROR: could not obtain lock on row in relation "accounts"`, второй пропускает занятые строки. `SKIP LOCKED`
даёт неконсистентную картину данных и годится для одного — разбора очереди несколькими воркерами:

```sql
CREATE TABLE jobs (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    status text NOT NULL DEFAULT 'queued',
    payload jsonb NOT NULL,
    run_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX jobs_queued_idx ON jobs (run_at) WHERE status = 'queued';

WITH next AS (
    SELECT id FROM jobs
    WHERE status = 'queued' AND run_at <= now()
    ORDER BY run_at, id
    LIMIT 2
    FOR UPDATE SKIP LOCKED
)
UPDATE jobs j SET status = 'running'
FROM next
WHERE j.id = next.id
RETURNING j.id, j.payload;
```

Каждый воркер получает свои задачи и не ждёт остальных. Цена такой очереди — частые `UPDATE` одной таблицы, то
есть нагрузка на [vacuum](../vacuum/index.md); длинная транзакция в соседнем сервисе быстро раздувает её. Оба
модификатора действуют только на блокировки строк: табличную `ROW SHARE` запрос всё равно ждёт.

## Advisory locks

Блокировки по произвольному числовому ключу, смысл которого задаёт приложение: «только один экземпляр cron-задачи»,
«только один пересчёт на клиента». Ключ — один `bigint` или пара `int`.

```sql
BEGIN;
SELECT pg_try_advisory_xact_lock(1001, 42) AS got;
COMMIT;
```

- `pg_advisory_xact_lock` / `pg_try_advisory_xact_lock` — до конца транзакции, снимается автоматически.
- `pg_advisory_lock` / `pg_try_advisory_lock` — до явного `pg_advisory_unlock` или конца сессии; откат транзакции
  её не снимает, повторные захваты нужно столько же раз отпустить.
- Сессионная блокировка привязана к серверному соединению. За PgBouncer в режиме transaction pooling соединение
  после транзакции уходит другому клиенту, и блокировка остаётся у чужой сессии — используйте транзакционный
  вариант (см. [connection-pooling](../../../performance/connection-pooling/index.md)).
- `SELECT pg_advisory_lock(id) FROM t WHERE ... LIMIT 100` опасен: функция может выполниться для строк, которые
  `LIMIT` потом отбросит, и лишние блокировки останутся до конца сессии. `LIMIT` нужно убирать в подзапрос.
- Advisory locks делят общую таблицу блокировок с обычными (`max_locks_per_transaction`: 64 по PostgreSQL 18 включительно,
  128 с версии 19), брать их сотнями тысяч нельзя.

## Deadlock

Две транзакции обновляют одни и те же две строки в разном порядке. Ждущий процесс через `deadlock_timeout` (1 с)
запускает проверку, находит цикл и обрывает одну из транзакций; какую именно — предсказать нельзя.

```text
ERROR:  deadlock detected
DETAIL:  Process 435469 waits for ShareLock on transaction 790; blocked by process 435472.
        Process 435472 waits for ShareLock on transaction 789; blocked by process 435469.
        Process 435469: BEGIN; UPDATE accounts SET balance = balance - 10 WHERE id = 1; ... WHERE id = 2; COMMIT;
        Process 435472: BEGIN; UPDATE accounts SET balance = balance - 5 WHERE id = 2; ... WHERE id = 1; COMMIT;
HINT:  See server log for query details.
CONTEXT:  while updating tuple (0,3) in relation "accounts"
```

Как читать: `waits for ShareLock on transaction N` — процесс ждёт завершения транзакции N, которая держит нужную
ему строку; `CONTEXT` называет строку (`ctid`) и таблицу, на которой он встал; тексты запросов обоих процессов
есть только в серверном логе, клиент получает первые две строки `DETAIL`. В логе виден последний оператор каждого
процесса, а не тот, которым была взята первая блокировка, — её приходится искать по коду.

Что делать:

- Брать блокировки в одном порядке: `SELECT ... WHERE id IN (...) ORDER BY id FOR UPDATE` перед изменениями, либо
  сортировать ключи в приложении перед пакетным `UPDATE`.
- Сокращать транзакции: чем меньше операторов между первой блокировкой и `COMMIT`, тем уже окно.
- Повторять транзакцию при SQLSTATE `40P01` — deadlock штатная ситуация, а не авария, если он редкий.
- Помнить про неявные блокировки: внешние ключи (`FOR KEY SHARE` на родителе) и триггеры.

## Диагностика

Кто кого блокирует прямо сейчас:

```sql
SELECT blocked.pid AS blocked_pid, left(blocked.query, 40) AS blocked_query,
       now() - blocked.query_start AS waiting,
       blocking.pid AS blocking_pid, blocking.state AS blocking_state,
       now() - blocking.xact_start AS blocking_xact_age, left(blocking.query, 40) AS blocking_query
FROM pg_stat_activity blocked
JOIN LATERAL unnest(pg_blocking_pids(blocked.pid)) AS b(pid) ON true
JOIN pg_stat_activity blocking ON blocking.pid = b.pid;
```

`pg_blocking_pids` возвращает и тех, кто держит конфликтующую блокировку, и тех, кто стоит в очереди впереди.
Корень проблемы — сессия, которая сама никого не ждёт; чаще всего у неё `state = 'idle in transaction'`. Функция
кратко берёт эксклюзивный доступ к менеджеру блокировок, вызывать её в цикле раз в секунду не стоит.

Блокировки конкретной таблицы:

```sql
SELECT l.pid, l.mode, l.granted, l.waitstart
FROM pg_locks l
WHERE l.relation = 'accounts'::regclass
ORDER BY l.granted DESC, l.waitstart;
```

Дальше по ситуации: `SELECT pg_cancel_backend(pid)` отменяет текущий запрос, `SELECT pg_terminate_backend(pid)`
завершает сессию (для `idle in transaction` поможет только он). Системная защита — таймауты
`idle_in_transaction_session_timeout` и `transaction_timeout` на роль приложения. В PostgreSQL 19 появилось
представление `pg_stat_lock` со статистикой ожиданий по типам блокировок.

## Источники

- [Explicit Locking](https://www.postgresql.org/docs/current/explicit-locking.html)
- [ALTER TABLE](https://www.postgresql.org/docs/current/sql-altertable.html)
- [SELECT: The Locking Clause](https://www.postgresql.org/docs/current/sql-select.html)
- [Lock Management](https://www.postgresql.org/docs/current/runtime-config-locks.html)
- [Client Connection Defaults: lock_timeout](https://www.postgresql.org/docs/current/runtime-config-client.html)
- [System Information Functions: pg_blocking_pids](https://www.postgresql.org/docs/current/functions-info.html)
- [PostgreSQL 19 Release Notes](https://www.postgresql.org/docs/current/release-19.html)
