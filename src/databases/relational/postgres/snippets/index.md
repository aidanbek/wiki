# PostgreSQL Snippets

Полезные практические запросы и команды для PostgreSQL — диагностика, обслуживание, повседневные задачи.

## Диагностика

- Активные запросы: `SELECT * FROM pg_stat_activity WHERE state != 'idle';`
- Самые тяжёлые запросы:
  `SELECT query, calls, total_exec_time, mean_exec_time FROM pg_stat_statements ORDER BY total_exec_time DESC LIMIT 20;`
- Ожидающие блокировку: `SELECT * FROM pg_locks l JOIN pg_stat_activity a ON l.pid = a.pid WHERE NOT l.granted;`
- Кто кого блокирует:
  `SELECT pid, pg_blocking_pids(pid) AS blocked_by, query FROM pg_stat_activity WHERE cardinality(pg_blocking_pids(pid)) > 0;`

## Размеры и обслуживание

- Размер таблиц:
  `SELECT relname, pg_size_pretty(pg_total_relation_size(relid)) FROM pg_catalog.pg_statio_user_tables ORDER BY pg_total_relation_size(relid) DESC;`
- Кандидаты в неиспользуемые индексы (без PK/UNIQUE; статистика своя на каждом узле и обнуляется `pg_stat_reset`):
  `SELECT s.relname, s.indexrelname, s.idx_scan FROM pg_stat_user_indexes s JOIN pg_index i ON i.indexrelid = s.indexrelid WHERE s.idx_scan = 0 AND NOT i.indisunique;`
- Зачем искать неиспользуемые и недостающие индексы — см.
  [index-strategies](../../../performance/indexing/index-strategies/index.md).
- Создание индекса без блокировки записи: `CREATE INDEX CONCURRENTLY ...` (не работает внутри транзакции; при сбое
  остаётся INVALID-индекс — удалить и создать заново).
- Прогресс `CREATE INDEX` / `REINDEX`:
  `SELECT pid, command, phase, blocks_done, blocks_total, tuples_done, tuples_total, current_locker_pid FROM pg_stat_progress_create_index;`
  Расшифровка фаз — в [index-types](../index-types/index.md#Создание-и-обслуживание).
- Размер TOAST-таблицы и метод сжатия значений — в [mvcc](../mvcc/index.md#toast-и-jsonb).

## Прочее

- Анализ запроса: `EXPLAIN (ANALYZE, BUFFERS) <query>;` (см. [execution-plan](../../../performance/query-optimization/execution-plan/index.md), [query-analysis](../../../performance/query-optimization/query-analysis/index.md)).

## См. также

- [locks](../locks/index.md) — запросы «кто кого блокирует» с разбором.
- [vacuum](../vacuum/index.md) — мёртвые строки, возраст transaction ID, прогресс `VACUUM`.
- [wal-and-replication](../wal-and-replication/index.md) — lag и состояние слотов.
