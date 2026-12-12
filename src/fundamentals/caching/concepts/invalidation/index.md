# Invalidation

Удаление или обновление устаревших данных в кэше — одна из двух «трудных задач» в CS.

## Главный trade-off

- Freshness ↔ performance: частая инвалидация = актуальность, но ниже hit rate; редкая = высокий hit rate, но риск
  stale.

## Стратегии

- **Time-based** — [TTL](ttl/index.md).
- **Event-based** — [purge](purge/index.md) (точечно), [ban](ban/index.md) (по паттерну).
- **Proactive** — [refresh](refresh/index.md), [SWR](swr/index.md) (отдать stale, обновить в фоне).
- В распределённых системах добавляется координация между кэш-узлами.

## См. также

- [resilience/thundering-herd](../../../../infrastructure/resilience/thundering-herd/index.md) — cache stampede после инвалидации.
