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
- [EXPLAIN](explain/index.md) — разбор планов `EXPLAIN (ANALYZE, BUFFERS)` по строкам, типы узлов, причины плохих
  планов.
- [Типы индексов](index-types/index.md) — B-tree, GIN, GiST, BRIN, Hash (есть ещё SP-GiST); partial, expression,
  covering, многоколоночные.
- [Snippets](snippets/index.md) — короткие запросы для диагностики и обслуживания.

## С чего начать при проблеме

| Симптом | Куда смотреть |
|---|---|
| запрос стал медленным | [explain](explain/index.md), затем [index-types](index-types/index.md) |
| таблица или индекс растут без роста данных | [vacuum](vacuum/index.md), держатель горизонта — в [mvcc](mvcc/index.md) |
| запросы висят, пул соединений исчерпан | [locks](locks/index.md): очередь за DDL или `idle in transaction` |
| `deadlock detected` в логах | [locks](locks/index.md) |
| заканчивается место в `pg_wal` | [wal-and-replication](wal-and-replication/index.md): слоты и архивирование |
| реплика отдаёт старые данные или отменяет запросы | [wal-and-replication](wal-and-replication/index.md): lag и конфликты |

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
