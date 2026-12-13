# Debezium (Log-based CDC)

Open-source CDC платформа поверх Kafka Connect. Читает transaction logs (PostgreSQL WAL, MySQL binlog; MongoDB — через
change streams, чтение oplog убрано в Debezium 2.0) и публикует change events в Kafka. Не нагружает БД запросами —
читает то, что СУБД и так пишет для репликации.

## Как работает

- Connector подключается как replication client (logical replication slot в Postgres, replica в MySQL).
- Initial snapshot существующих данных, затем streaming инкрементальных изменений из лога.
- Каждое событие содержит `before`/`after` состояние строки + метаданные (LSN, timestamp, table, op-type).
- В PostgreSQL полный `before` есть только при `REPLICA IDENTITY FULL` (ценой роста WAL); по умолчанию — максимум
  колонки первичного ключа.

## Гарантии

- At-least-once delivery, сохраняет порядок изменений в рамках партиции.
- Поддержка schema evolution, фильтрации таблиц/колонок, SMT-трансформаций.
- Exactly-once доставка в Kafka — на стороне source (exactly-once source в Kafka Connect); consumer всё равно нужна
  идемпотентная обработка или транзакционная запись offset вместе с результатом.

## Когда использовать / подводные камни

- Replication, cache invalidation, event sourcing, ETL, синхронизация микросервисов (см. outbox pattern в соседнем
  разделе [patterns](../patterns/index.md)).
- Требует управления replication slots — забытый slot копит WAL и переполняет диск.
- Tombstone-события для DELETE; нужно корректно обрабатывать на стороне consumer.
- Завязка на Kafka/Kafka Connect — операционная сложность (можно через Debezium Server без Kafka).

## См. также

- [Change Data Capture](../index.md) — обзор подходов, включая triggers и polling.
- [PostgreSQL: логическое декодирование для CDC](../../relational/postgres/wal-and-replication/index.md#Логическое-декодирование-для-cdc-pgoutput-heartbeat-снапшоты)
  — настройки PostgreSQL и коннектора: `pgoutput`, publication, heartbeat, инкрементальные снапшоты, слоты.
- [Outbox](../../../distributed-systems/distributed-transactions/outbox/index.md) — Outbox Event Router,
  `pg_logical_emit_message` и Debezium Server с приёмником RabbitMQ.
