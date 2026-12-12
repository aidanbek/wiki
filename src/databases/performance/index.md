# Database Performance

Как заставить БД отвечать быстро под нагрузкой. Большинство проблем производительности — это запросы без подходящих
индексов и лишние обращения к БД.

## Темы

- [Indexing](indexing/index.md) — структуры для быстрого поиска (B-tree, hash, составные, стратегии).
- [Query-Optimization](query-optimization/index.md) — анализ и ускорение запросов (EXPLAIN, slow log).
- [Caching](caching/index.md) — материализованные представления и кэш результатов запросов.
- [Connection-Pooling](connection-pooling/index.md) — переиспользование соединений.
- [N-Plus-One](n-plus-one/index.md) — устранение лавины мелких запросов из ORM.

## Подход к оптимизации

- Измерять до оптимизации: найти реально дорогие запросы (по total time), затем чинить точечно.
- Сначала запрос/индекс/схема, потом кэш; не кэшировать плохой запрос вслепую (см. [query-analysis](query-optimization/query-analysis/index.md), [indexing](indexing/index.md)).

## См. также

- [fundamentals/performance](../../fundamentals/performance/index.md) — производительность системы в целом.
