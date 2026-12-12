# API Composition

Паттерн для запроса данных, разбросанных по нескольким сервисам. Композитор дёргает сервисы и склеивает результаты в
памяти. Пример: детали товара + наличие + отзывы из разных микросервисов в одном ответе.

## Сложности

- Производительность: последовательные вызовы медленны — нужен parallel fetching.
- Partial failures — стратегии fallback, если один из сервисов недоступен.
- Согласованность данных — eventual consistency.

## Альтернативы

- CQRS (materialized views), GraphQL (client-driven composition), [BFF](../bff/index.md).
- Trade-off: гибкость vs сложность; кэширование композиций помогает производительности.

## См. также

- [API Gateway Patterns](../../api-gateway/patterns/index.md) — композиция на шлюзе (Aggregation).
