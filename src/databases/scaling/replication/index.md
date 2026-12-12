# Replication

Копирование данных на несколько узлов. Даёт масштабирование чтений, отказоустойчивость и географическую близость к
пользователям.

## Топологии

- Single-leader (master-replica): запись в лидера, чтение с реплик — самый частый вариант.
- Multi-leader и leaderless (Dynamo-style) — выше доступность, но конфликты записи.

## Режимы

- Synchronous: лидер ждёт подтверждения реплики → подтверждённая запись не теряется, но выше latency и риск блокировки.
  В PostgreSQL чтение с реплики сразу после COMMIT может быть stale; видимость даёт `synchronous_commit = remote_apply`.
- Asynchronous: быстрее, но replication lag → возможны stale reads с реплик.

## Реализация и нюансы

- Statement-based (SQL-команды) vs физическая (поток WAL в PostgreSQL) vs логическая (построчные изменения: row-based
  binlog в MySQL, logical replication в PostgreSQL).
- Failover на реплику при падении лидера (нужен механизм promotion); read-your-writes ломается из-за lag (см.
  [load-balancing](../load-balancing/index.md), [scaling/sharding](../sharding/index.md)).

## См. также

- [PostgreSQL: WAL и репликация](../../relational/postgres/wal-and-replication/index.md) — настройка потоковой и
  логической репликации, слоты, измерение lag, failover.
