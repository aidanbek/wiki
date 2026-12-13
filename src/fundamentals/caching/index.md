# Caching

Хранение копий данных в быстром хранилище для ускорения повторных обращений — базовая оптимизация на всех уровнях: CPU
(L1/L2/L3), память, диск, сеть, приложение.

## На чём держится

- Принцип локальности: temporal (недавно использованное вероятно понадобится снова) и spatial (данные рядом тоже).
- Компромисс между скоростью доступа, объёмом хранения и консистентностью.

## Два ключевых вопроса

- **Что кэшировать** — по популярности и стоимости получения.
- **Как долго хранить** — TTL и invalidation (см. [caching/concepts/invalidation](concepts/invalidation/index.md), [caching/concepts/cache-strategies](concepts/cache-strategies/index.md)).

## См. также

- [resilience/thundering-herd](../../infrastructure/resilience/thundering-herd/index.md) — cache stampede и его митигации.
- [databases/performance/caching](../../databases/performance/caching/index.md) — кэширование результатов запросов
  БД.
- [Redis: память и вытеснение](../../databases/nosql/key-value/redis/memory-and-eviction/index.md) — политики `maxmemory-policy`, приближённые LRU/LFU, hit ratio.
