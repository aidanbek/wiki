# Eventual Consistency

Реплики могут временно расходиться, но при отсутствии новых обновлений в конечном итоге сходятся к одинаковому
состоянию. Классический выбор AP в CAP: доступность и устойчивость к разделению важнее мгновенной согласованности.

## Свойства

- Высокая availability и partition tolerance, низкая latency записи/чтения.
- Требует механизма разрешения конфликтов: last-write-wins, version vectors, CRDT, application-level merge.
- Возможны stale reads — приложение должно это допускать.

## Когда использовать

- Dynamo-style БД (Cassandra, DynamoDB), DNS, CDN, кэши, счётчики «лайков».
- Большой масштаб и геораспределённость, где координация на каждую запись неприемлема.

## Подводные камни

- Read-your-writes/monotonic-reads не гарантированы из коробки — нужны session-гарантии.
- LWW может терять обновления; конфликты нужно проектировать осознанно (см. [causal-consistency](../causal-consistency/index.md) как усиление).

## См. также

- [consistency-model](../../theory/consistency-model/index.md) — место eventual в спектре гарантий.
- [distributed-systems/eventual-consistency](../../../distributed-systems/distributed-transactions/eventual-consistency/index.md)
  — eventual consistency в распределённых транзакциях.
