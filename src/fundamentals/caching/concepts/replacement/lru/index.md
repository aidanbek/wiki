# LRU (Least Recently Used)

Удаляет запись, не использовавшуюся дольше всех — ставка на temporal locality.

## Как работает

- Linked list / ordered структура; позиция обновляется при каждом доступе.

## Trade-offs

- Популярна и эффективна для большинства нагрузок, хорошая hit rate.
- Overhead на обновление порядка; слаба на sequential scans (один проход вымывает кэш).
- Приближения LRU вместо строгого порядка: Redis — eviction sampling (по умолчанию `noeviction`; ещё LFU с 4.0 и LRM
  с 8.6), Memcached — segmented LRU (с 1.5), Linux page cache — LRU или MGLRU.

## См. также

- [algorithms/data-structures/advanced/lru-cache](../../../../algorithms/data-structures/advanced/lru-cache.md) — LRU
  как структура данных.
- [Redis: память и вытеснение](../../../../../databases/nosql/key-value/redis/memory-and-eviction/index.md) — приближённый LRU, `maxmemory-samples`, выбор политики.
