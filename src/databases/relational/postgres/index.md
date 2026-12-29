# PostgreSQL

Open-source объектно-реляционная СУБД с акцентом на корректность, соответствие стандартам и расширяемость. Часто
выбор по умолчанию для новых проектов: полноценный ACID, богатые типы (JSON/JSONB, массивы, диапазоны, hstore,
пользовательские типы, полнотекст, GIS через PostGIS), расширения (`pg_stat_statements`, `pgvector`, TimescaleDB),
встроенная физическая и логическая (с версии 10) репликация, никаких лицензионных платежей.

Актуальная мажорная версия на декабрь 2026 — PostgreSQL 19 (вышла 19 ноября 2026). Подстраницы сверены с её
документацией, примеры в них выполнены на 18.6; отличия между версиями отмечены в тексте.

## Подстраницы

- [MVCC](mvcc/index.md) — версии строк, `xmin`/`xmax`, снимки, HOT-обновления, чем вредны длинные транзакции.
- [VACUUM и autovacuum](vacuum/index.md) — bloat, пороги срабатывания, freeze и wraparound, диагностика,
  `VACUUM FULL` / `REPACK` / `pg_repack`.
- [Блокировки](locks/index.md) — режимы и конфликты, очередь блокировок и DDL, `lock_timeout`, `SKIP LOCKED`,
  advisory locks, deadlock.
- [WAL и репликация](wal-and-replication/index.md) — checkpoint, потоковая и логическая репликация, слоты, lag,
  failover и Patroni.
- [Роли и права](roles-and-privileges/index.md) — владелец, миграции, приложение и чтение под разными ролями, права по
  умолчанию, `pg_hba.conf`.
- [EXPLAIN](explain/index.md) — разбор планов `EXPLAIN (ANALYZE, BUFFERS)` по строкам, типы узлов, причины плохих
  планов.
- [Типы индексов](index-types/index.md) — B-tree, GIN, GiST, BRIN, Hash (есть ещё SP-GiST); partial, expression,
  covering, многоколоночные.
- [Полнотекстовый и нечёткий поиск](full-text-search/index.md) — `tsvector`, словари и синонимы, `pg_trgm`, артикулы.
- [Snippets](snippets/index.md) — короткие запросы для диагностики и обслуживания.
- [Резервное копирование PostgreSQL](../../../infrastructure/backup-recovery/postgresql/index.md) — `pg_dump` против
  физической копии, pgBackRest, Barman, WAL-G, PITR; проверка —
  [тестовое восстановление](../../../infrastructure/backup-recovery/restore-testing/index.md).

## С чего начать при проблеме

| Симптом | Куда смотреть |
|---|---|
| запрос стал медленным | [explain](explain/index.md), затем [index-types](index-types/index.md) |
| таблица или индекс растут без роста данных | [vacuum](vacuum/index.md), держатель горизонта — в [mvcc](mvcc/index.md) |
| запросы висят, пул соединений исчерпан | [locks](locks/index.md): очередь за DDL или `idle in transaction` |
| `deadlock detected` в логах | [locks](locks/index.md) |
| заканчивается место в `pg_wal` | [wal-and-replication](wal-and-replication/index.md): слоты и архивирование |
| реплика отдаёт старые данные или отменяет запросы | [wal-and-replication](wal-and-replication/index.md): lag и конфликты |

## Базовая настройка

Значения по умолчанию рассчитаны на запуск где угодно, а не на выделенный сервер. Параметры, которые меняют
первыми:

| Параметр | По умолчанию | Ориентир | Применение |
|---|---|---|---|
| `shared_buffers` | 128 MB | 25% RAM выделенного сервера; больше 40% обычно не помогает | рестарт |
| `effective_cache_size` | 4 GB | `shared_buffers` + ожидаемый кэш ОС, обычно 50–75% RAM | без рестарта |
| `max_connections` | 100 | по числу соединений пула, а не клиентов | рестарт |
| `work_mem` | 4 MB | от числа одновременных запросов, см. ниже | на сессию |
| `maintenance_work_mem` | 64 MB | сотни MB — 1 GB: `VACUUM`, `CREATE INDEX` | без рестарта |
| `random_page_cost` | 4 | 1.1–2 на SSD, см. [explain](explain/index.md) | без рестарта |
| `max_wal_size` | 1 GB | чтобы checkpoint шёл по таймеру, см. [wal-and-replication](wal-and-replication/index.md) | без рестарта |

`shared_buffers` — собственный кэш страниц PostgreSQL. Чтение идёт через него и дополнительно через страничный
кэш ОС (двойное кэширование), поэтому отдавать ему всю память бессмысленно: документация называет стартовым
значением 25% RAM и не ждёт выигрыша выше 40%. Увеличение `shared_buffers` обычно требует поднять
`max_wal_size`, иначе checkpoint'ы пишут больший объём изменённых страниц за то же время. Попадает ли запрос в
кэш, видно по `Buffers: shared hit / read` в [EXPLAIN](explain/index.md); `read` не означает диск — страница
могла прийти из кэша ОС. `effective_cache_size` память не выделяет: это подсказка планировщику, сколько данных
вероятно закэшировано, от неё зависит цена индексного доступа.

`max_connections` — число backend-процессов, а не пропускная способность. Каждое соединение — процесс со своей
памятью (кэш каталога, планы prepared statements) и местом в общих структурах: таблица блокировок рассчитана на
`max_locks_per_transaction × max_connections` объектов, а снимок MVCC строится обходом списка всех backend'ов.
Сотни активных соединений на десятке ядер дают меньше транзакций в секунду, чем десятки: процессы конкурируют
за CPU и блокировки. Поэтому значение держат небольшим (десятки — первые сотни), а клиентов мультиплексирует пул
(см. [connection-pooling](../../performance/connection-pooling/index.md)). Что учесть:

- Из лимита вычитаются `superuser_reserved_connections` (3) и `reserved_connections` (0, роль
  `pg_use_reserved_connections`): при исчерпании администратор всё ещё может войти.
- На реплике `max_connections` должен быть не меньше, чем на primary, иначе запросы на ней не разрешаются;
  повышают сначала на репликах, понижают — сначала на primary.
- Потребность считают от приложения: `pm.max_children` каждого пода PHP-FPM × число подов + воркеры очередей +
  cron + миграции + мониторинг. Без пула каждый процесс PHP держит своё соединение, и горизонтальное
  масштабирование подов упирается в `max_connections` раньше, чем в CPU базы.
- Память под запросы оценивают сверху как `work_mem` × узлы сортировки и хеширования в плане × параллельные
  процессы × активные соединения. Поэтому `work_mem` поднимают не глобально, а на роль или транзакцию:
  `ALTER ROLE reporting SET work_mem = '64MB'`, `SET LOCAL work_mem = '256MB'`.

Текущие значения, источник и необходимость рестарта:

```sql
SELECT name, setting, unit, source, pending_restart
FROM pg_settings
WHERE name IN ('shared_buffers', 'effective_cache_size', 'max_connections', 'work_mem',
               'maintenance_work_mem', 'random_page_cost', 'max_wal_size');

SELECT count(*) AS total,
       count(*) FILTER (WHERE state = 'active') AS active,
       count(*) FILTER (WHERE state = 'idle in transaction') AS idle_in_tx,
       current_setting('max_connections')::int AS max_connections
FROM pg_stat_activity
WHERE backend_type = 'client backend';
```

## Особенности, которые определяют эксплуатацию

- MVCC без undo-журнала: старые версии строк остаются в таблице, поэтому нужен autovacuum, а интенсивные `UPDATE`
  дают bloat.
- Каждое соединение — отдельный backend-процесс, поэтому при большом числе клиентов нужен пул (PgBouncer, см.
  [connection-pooling](../../performance/connection-pooling/index.md)).
- Большинство `ALTER TABLE` берут `ACCESS EXCLUSIVE`; безопасные приёмы изменения схемы — в
  [zero-downtime migrations](../../migrations/zero-downtime/index.md).
- Transaction ID 32-битный: заморозка старых строк — обязательное обслуживание, а не оптимизация.
- Масштабирование чтения — репликами, записи — вертикально или шардированием на уровне приложения (см.
  [replication](../../scaling/replication/index.md), [partitioning](../../scaling/partitioning/index.md)).

## Источники

- [Resource Consumption](https://www.postgresql.org/docs/current/runtime-config-resource.html)
- [Connections and Authentication](https://www.postgresql.org/docs/current/runtime-config-connection.html)
- [Query Planning](https://www.postgresql.org/docs/current/runtime-config-query.html)
