# N+1 Query Problem

Анти-паттерн: 1 запрос за списком сущностей + по 1 запросу за связанными данными каждой из N сущностей = N+1 запросов
вместо одного-двух. Классическая беда ORM с lazy loading.

## Симптомы

- В логах БД серия почти одинаковых запросов с разными id.
- Latency линейно растёт с размером списка; БД завалена мелкими запросами.

## Решения

- Eager loading: притянуть связанные данные сразу — JOIN (`JOIN FETCH` в Hibernate) или отдельный запрос
  `WHERE id IN (...)` (`with` в Eloquent, `includes` в Rails).
- Batch loading: накопить ключи и загрузить одним запросом `WHERE id IN (...)` (паттерн DataLoader в GraphQL).
- Кэширование связанных данных.

## Профилактика

- Включать логирование запросов в dev, ставить лимиты/детекторы N+1 в тестах.
- Понимать, когда ORM делает lazy load, и осознанно выбирать eager (см. [query-analysis](../query-optimization/query-analysis/index.md)).
- Для Eloquent — `with`, `preventLazyLoading` и подсчёт запросов в тестах: [Laravel Eloquent](../../../languages/php/laravel/eloquent/index.md).
