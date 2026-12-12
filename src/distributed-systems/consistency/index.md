# Consistency Models

Гарантии порядка и видимости обновлений в распределённых/конкурентных системах: какие результаты чтений допустимы
относительно записей. На практике это выбор компромисса между корректностью, доступностью и latency.

## Спектр (от сильного к слабому)

- Linearizable (strongest): операции выглядят атомарными в реальном времени — дорого.
- Sequential: единый порядок для всех, но не обязательно совпадает с реальным временем.
- Causal: сохраняется причинно-следственный порядок.
- Eventual (weakest): сходимость со временем, без гарантий порядка.

## Session-гарантии

- Read-your-writes, monotonic reads/writes, writes-follow-reads — промежуточные практичные гарантии.

## Подразделы

- [Strong Consistency](strong-consistency/index.md) — все чтения видят последнюю запись (CP в CAP); дорого, но корректно.
- [Eventual Consistency](eventual-consistency/index.md) — реплики сходятся со временем (AP в CAP); доступно и быстро, но
  возможны stale reads.
- [Causal Consistency](causal-consistency/index.md) — сохраняется причинно-следственный порядок; промежуточный вариант.

## Как выбирать

- От требований use case — корректность vs latency/availability: банкинг/остатки → strong; ленты/счётчики/кэш →
  eventual; чаты/коллаборация → causal.
- Сильнее → больше координации и latency (см. [cap-theorem](../../databases/theory/cap-theorem/index.md)).
- Часто в одной системе сочетают: strong для критичных сущностей, eventual для остального.

## См. также

- [distributed-transactions](../distributed-transactions/index.md) — согласованность между сервисами: 2PC, saga.
- [isolation-level](../../databases/theory/isolation-level/index.md) — гарантии для конкурентных транзакций внутри
  одной БД.
