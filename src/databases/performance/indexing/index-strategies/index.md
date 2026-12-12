# Index Strategies

Продвинутые приёмы индексирования за пределами «просто создать индекс на колонку».

## Виды специализированных индексов

- Covering index: включает все колонки SELECT (INCLUDE) → результат целиком из индекса, без table lookup. В PostgreSQL
  — только для страниц, помеченных all-visible в visibility map; иначе Heap Fetches (нужен свежий VACUUM).
- Partial index: только подмножество строк (`WHERE` в `CREATE INDEX`) — меньше и быстрее (например, только активные
  записи).
- Function-based/expression index: на вычисленном значении (`lower(email)`, выражения, JSON-поля).

## Мониторинг

- Неиспользуемые индексы — пустая трата записи/места (pg_stat_user_indexes; запрос — в
  [postgres/snippets](../../../relational/postgres/snippets/index.md)).
- Недостающие индексы — медленные запросы (slow log, seq scans в EXPLAIN).

## Принципы

- Индексировать под реальные паттерны запросов, а не «на всякий случай».
- Регулярный аудит: удалять мёртвые, добавлять под новые запросы (см. [composite-indexes](../composite-indexes/index.md), [query-optimization](../../query-optimization/index.md)).
