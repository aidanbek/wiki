# Resilience

Устойчивость системы к сбоям. Исходит из того, что зависимости рано или поздно откажут или затормозят, и описывает, как
локализовать ущерб, чтобы отказ одного компонента не превратился в каскадное падение всей системы.

## Паттерны

- [Timeout-Strategies](timeout-strategies/index.md) — ограничение времени ожидания, чтобы не зависнуть навсегда.
- [Retry-Patterns](retry-patterns/index.md) — управляемые повторы транзиентных ошибок.
- [Circuit-Breaker](circuit-breaker/index.md) — отключение вызовов к явно сбойному сервису.
- [Fallback-Patterns](fallback-patterns/index.md) — запасное поведение при недоступности зависимости.
- [Bulkhead](bulkhead/index.md) — изоляция ресурсов, чтобы один сбой не съел всё.
- [Rate-Limiting](rate-limiting/index.md) — ограничение частоты запросов, защита от перегрузки.
- [Chaos-Engineering](chaos-engineering/index.md) — намеренное внесение сбоев для проверки устойчивости.

## Как они сочетаются

- Базовый стек вызова: timeout → retry (для транзиентных ошибок) → circuit breaker (когда повторы не помогают) →
  fallback.
- Bulkhead и rate limiting ограничивают радиус поражения; chaos engineering проверяет, что всё это реально работает.
- Все повторы безопасны только при идемпотентности (см. [async-processing/patterns](../async-processing/patterns/index.md)).
