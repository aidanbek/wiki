# MVCC в PostgreSQL

PostgreSQL не меняет строку на месте: `UPDATE` пишет новую версию строки (tuple), а старую оставляет, пока она
может быть видна хоть одной транзакции. Поэтому читатели не блокируют писателей, а платой становятся мёртвые
версии, которые кто-то должен убирать (см. [vacuum](../vacuum/index.md)). Уровни изоляции и аномалии разобраны в
[isolation-level](../../../theory/isolation-level/index.md); здесь — как это устроено физически.

Текст сверен с документацией PostgreSQL 19 (актуальная версия с 19 ноября 2026), примеры выполнены на 18.6.

## Версии строк: xmin, xmax, ctid

У каждой версии строки есть системные колонки: `xmin` — ID транзакции, создавшей версию; `xmax` — ID транзакции,
удалившей её (0, если не удалялась); `ctid` — физический адрес «(страница, номер указателя)».

```sql
CREATE TABLE accounts (id int PRIMARY KEY, balance int NOT NULL, note text);
INSERT INTO accounts VALUES (1, 100, 'a');
SELECT ctid, xmin, xmax, * FROM accounts;
UPDATE accounts SET balance = 90 WHERE id = 1;
SELECT ctid, xmin, xmax, * FROM accounts;
```

```text
 ctid  | xmin | xmax | id | balance | note
 (0,1) |  754 |    0 |  1 |     100 | a

 ctid  | xmin | xmax | id | balance | note
 (0,2) |  755 |    0 |  1 |      90 | a
```

После `UPDATE` запрос видит только новую версию `(0,2)`, но старая `(0,1)` никуда не делась. Расширение
`pageinspect` показывает страницу целиком, включая невидимые версии (функции доступны только суперпользователю):

```sql
CREATE EXTENSION pageinspect;
SELECT lp, lp_flags, t_xmin, t_xmax, t_ctid, raw_flags
FROM heap_page_items(get_raw_page('accounts', 0)),
     LATERAL heap_tuple_infomask_flags(t_infomask, t_infomask2);
```

```text
 lp | lp_flags | t_xmin | t_xmax | t_ctid | raw_flags
  1 |        1 |    754 |    755 | (0,2)  | {HEAP_HASVARWIDTH,HEAP_XMIN_COMMITTED,HEAP_XMAX_COMMITTED,HEAP_HOT_UPDATED}
  2 |        1 |    755 |      0 | (0,2)  | {HEAP_HASVARWIDTH,HEAP_XMIN_COMMITTED,HEAP_XMAX_INVALID,HEAP_UPDATED,HEAP_ONLY_TUPLE}
```

Что здесь видно:

- Старая версия (`lp = 1`) получила `t_xmax = 755` и ссылку `t_ctid = (0,2)` на преемника — так строится цепочка
  версий.
- `HEAP_XMIN_COMMITTED` / `HEAP_XMAX_COMMITTED` — hint bits: статус транзакции закэширован в самой версии, чтобы не
  ходить за ним в журнал статусов (`pg_xact`). Их проставляет первый, кто прочитал версию после коммита, поэтому
  `SELECT` после массовой загрузки может «пачкать» страницы и писать на диск.
- Ненулевой `xmax` не значит «строка удалена». Если удаляющая транзакция откатилась, `xmax` остаётся в версии, а
  строка видна: после `BEGIN; DELETE ...; ROLLBACK;` тот же запрос показал `xmax = 756` у живой строки. В `xmax`
  же записываются блокировки строк (`SELECT ... FOR UPDATE`, см. [locks](../locks/index.md)).
- `ctid` меняется при каждом `UPDATE` и при перезаписи таблицы (`VACUUM FULL`, `CLUSTER`, `REPACK`), поэтому как
  идентификатор строки он не годится.

## Снимки и видимость

Снимок (snapshot) — это ответ на вопрос «какие транзакции для меня уже завершились». Его можно посмотреть:

```sql
SELECT pg_current_snapshot();
```

Формат — `xmin:xmax:xip_list`, например `10:20:10,14,15`: все ID меньше 10 завершены; ID от 20 и выше ещё не
завершены и невидимы; 10, 14 и 15 выполнялись в момент снимка. Версия строки видна снимку, если транзакция из её
`xmin` закоммичена и завершилась до снимка, а транзакция из `xmax` — нет (или её нет, или она откатилась).

Когда берётся снимок, зависит от уровня изоляции:

- Read Committed (по умолчанию) — новый снимок на каждый оператор. Два `SELECT` в одной транзакции могут увидеть
  разные данные. `UPDATE`/`DELETE`, наткнувшись на строку, которую меняет другая транзакция, ждут её завершения и
  затем перепроверяют `WHERE` на обновлённой версии.
- Repeatable Read — один снимок на транзакцию, берётся на первом операторе после `BEGIN` (не на самом `BEGIN`).
  Попытка изменить строку, которую после снимка изменил кто-то другой, завершается ошибкой
  `could not serialize access due to concurrent update` (SQLSTATE `40001`) — транзакцию нужно повторить целиком.
- Serializable — тот же снимок плюс отслеживание зависимостей чтения-записи (SSI); предикатные блокировки видны в
  `pg_locks` как `SIReadLock` и никого не блокируют.

Полезные функции: `pg_current_xact_id()` (присваивает ID, если его ещё нет), `pg_current_xact_id_if_assigned()`,
`pg_xact_status(xid8)`. Семейство `txid_*` помечено в документации устаревшим.

Важное следствие: в индексах информации о видимости нет. Найдя запись в индексе, PostgreSQL идёт в таблицу
проверять версию — кроме страниц, помеченных all-visible в visibility map. Поэтому Index Only Scan быстр только на
таблицах, по которым недавно прошёл `VACUUM` (см. [index-types](../index-types/index.md)).

## HOT-обновления

Обычный `UPDATE` создаёт новую версию строки и новую запись в каждом индексе таблицы, даже если индексируемые
колонки не менялись. Heap-Only Tuple (HOT) избавляет от второй части. Условия:

- обновление не меняет ни одну колонку, на которую ссылаются индексы таблицы (кроме BRIN — summarizing-индексы
  не мешают);
- на той же странице есть место для новой версии.

В выводе выше это флаги `HEAP_HOT_UPDATED` у старой версии и `HEAP_ONLY_TUPLE` у новой: индекс по-прежнему
указывает на `lp = 1`, а до актуальной версии доходят по цепочке внутри страницы. Второй выигрыш — промежуточные
версии такой цепочки вычищаются при обычных обращениях к странице, включая `SELECT`, не дожидаясь `VACUUM`. После
очистки указатель `lp = 1` превращается в redirect (`lp_flags = 2`).

Доля HOT-обновлений по таблицам:

```sql
SELECT relname, n_tup_upd, n_tup_hot_upd,
       round(100.0 * n_tup_hot_upd / nullif(n_tup_upd, 0), 1) AS hot_pct
FROM pg_stat_user_tables
WHERE n_tup_upd > 0
ORDER BY n_tup_upd DESC;
```

Если таблица часто обновляется, а `hot_pct` низкий, причины две:

- Обновляемая колонка проиндексирована. Типичный случай — индекс по `updated_at` или по счётчику, который меняется
  на каждый запрос. Стоит проверить, нужен ли этот индекс.
- На страницах нет места. Помогает `ALTER TABLE t SET (fillfactor = 85)`: страницы заполняются не до конца
  (по умолчанию у таблиц 100). Настройка действует на вновь записываемые страницы; чтобы применить её к уже
  существующим, таблицу нужно перезаписать. Колонка `n_tup_newpage_upd` показывает, сколько обновлений ушло на
  другую страницу.

## Почему вредны длинные транзакции

`VACUUM` может удалить мёртвую версию, только если она не видна ни одному существующему снимку. Границу задаёт
самый старый снимок в кластере — горизонт xmin. Одна забытая транзакция останавливает очистку всех таблиц базы,
а не только тех, которые она читала.

Проверка: в одной сессии открыта транзакция Repeatable Read, в другой обновлены все 200 000 строк таблицы и
запущен `VACUUM (VERBOSE)`:

```text
tuples: 0 removed, 400000 remain, 200000 are dead but not yet removable
removable cutoff: 779, which was 1 XIDs old when operation ended
```

Таблица выросла с 28 MB до 57 MB, и `VACUUM` ничего не смог убрать, пока транзакция не завершилась. Последствия
в порядке нарастания: bloat таблиц и индексов → замедление запросов, которые перебирают мёртвые версии → отставание
заморозки и риск transaction ID wraparound.

Горизонт удерживают четыре источника, и проверять нужно все:

```sql
SELECT 'backend' AS source, pid::text AS who, age(backend_xmin) AS xmin_age, state,
       now() - xact_start AS xact_age
FROM pg_stat_activity
WHERE backend_xmin IS NOT NULL
UNION ALL
SELECT 'slot', slot_name, age(coalesce(xmin, catalog_xmin)), active::text, NULL
FROM pg_replication_slots
WHERE coalesce(xmin, catalog_xmin) IS NOT NULL
UNION ALL
SELECT 'prepared xact', gid, age(transaction), NULL, now() - prepared
FROM pg_prepared_xacts
ORDER BY xmin_age DESC;
```

- Сессии: долгий запрос или `idle in transaction`. В `pg_stat_activity` это `state`, `xact_start`, `backend_xid`
  (транзакция что-то записала) и `backend_xmin` (держит снимок).
- Replication slots: неактивный слот держит и WAL, и горизонт (см.
  [wal-and-replication](../wal-and-replication/index.md)).
- Prepared transactions (`PREPARE TRANSACTION` без `COMMIT PREPARED`) — живут даже после рестарта сервера.
- Реплика с `hot_standby_feedback = on`: её долгие запросы удерживают очистку на primary.

Защита на уровне настроек (все три по умолчанию выключены, значение `0`):

- `idle_in_transaction_session_timeout` — рвёт сессию, простаивающую внутри открытой транзакции;
- `transaction_timeout` (с PostgreSQL 17) — ограничивает длительность транзакции целиком;
- `statement_timeout` — ограничивает один оператор.

Задавать их удобнее на роль приложения (`ALTER ROLE app SET idle_in_transaction_session_timeout = '30s'`), чтобы
не задеть миграции и аналитику. На стороне приложения правило одно: не держать транзакцию открытой, пока идёт
HTTP-вызов, ожидание очереди или пользовательский ввод.

## Что из этого следует на практике

- Частый `UPDATE` широкой строки дорог: каждая версия — полная копия строки. Часто меняющиеся счётчики и статусы
  имеет смысл держать в узкой отдельной таблице.
- `DELETE` большого объёма не освобождает место сразу и оставляет работу для `VACUUM`; для данных с временем жизни
  дешевле `DROP`/`DETACH` партиции (см. [partitioning](../../../scaling/partitioning/index.md)).
- `SELECT count(*)` обязан проверить видимость каждой версии, поэтому на большой таблице он не бывает мгновенным.
- Долгая аналитика на primary и нагруженный OLTP плохо совместимы: аналитический запрос держит горизонт. Её место
  — на реплике, с пониманием цены `hot_standby_feedback`.

## Источники

- [Concurrency Control: Transaction Isolation](https://www.postgresql.org/docs/current/transaction-iso.html)
- [System Columns](https://www.postgresql.org/docs/current/ddl-system-columns.html)
- [Heap-Only Tuples (HOT)](https://www.postgresql.org/docs/current/storage-hot.html)
- [pageinspect](https://www.postgresql.org/docs/current/pageinspect.html)
- [System Information Functions: Transaction ID and Snapshot](https://www.postgresql.org/docs/current/functions-info.html)
- [The Cumulative Statistics System](https://www.postgresql.org/docs/current/monitoring-stats.html)
- [Client Connection Defaults: timeouts](https://www.postgresql.org/docs/current/runtime-config-client.html)
