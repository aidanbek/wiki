# Caching Concepts

Фундамент работы кэша: как он взаимодействует с источником данных и как поддерживается актуальность.

## Что внутри

- [**Cache strategies**](cache-strategies/index.md) — паттерны чтения и записи
  (cache-aside, read/write-through, write-back, write-around).
- [**Invalidation**](invalidation/index.md) — удаление и обновление устаревших данных (TTL, purge, ban, SWR, refresh).
- [**Replacement**](replacement/index.md) — что вытеснять при переполнении (LRU, LFU, FIFO).
