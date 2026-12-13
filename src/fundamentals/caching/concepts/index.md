# Понятия кэширования

Три независимых решения, которые принимаются для любого кэша, от Redis до CDN: как значение попадает в кэш и
как туда доходят записи, как кэш узнаёт об изменении источника, что удаляется при нехватке памяти.

| Вопрос | Подраздел | Варианты |
|---|---|---|
| кто и когда читает источник и пишет в кэш | [стратегии](cache-strategies/index.md) | [cache-aside](cache-strategies/cache-aside/index.md), [read-through](cache-strategies/read-through/index.md), [write-through](cache-strategies/write-through/index.md), [write-behind](cache-strategies/write-back/index.md), [write-around](cache-strategies/write-around/index.md) |
| как значение перестаёт считаться актуальным | [инвалидация](invalidation/index.md) | [TTL](invalidation/ttl/index.md), [purge](invalidation/purge/index.md), [ban](invalidation/ban/index.md), [SWR](invalidation/swr/index.md), [refresh](invalidation/refresh/index.md) |
| что удалять, когда память закончилась | [вытеснение](replacement/index.md) | [LRU](replacement/lru/index.md), [LFU](replacement/lfu/index.md), [FIFO](replacement/fifo/index.md), [random](replacement/random/index.md) |

Истечение и вытеснение — разные механизмы. Истечение удаляет значение, потому что оно могло устареть: это вопрос
корректности, и срок задаёт автор кода. Вытеснение удаляет значение, потому что не хватает памяти: это вопрос
ёмкости, и жертву выбирает хранилище. Ключ с TTL в сутки может быть вытеснен через минуту; ключ без TTL при
политике `volatile-*` в Redis не будет вытеснен никогда.

## Порядок чтения

1. [Стратегии](cache-strategies/index.md) — сравнительная таблица и выбор; для стека PHP + Redis почти всегда
   получается cache-aside.
2. [Инвалидация](invalidation/index.md) — как сочетать TTL с событийным сбросом.
3. [Вытеснение](replacement/index.md) — нужно при настройке `maxmemory-policy` и при выборе библиотеки
   локального кэша.

Страницы подраздела описывают механику. Код под Laravel, гонки и сценарии отказа вынесены на прикладные
страницы: [cache stampede](../cache-stampede/index.md),
[согласованность «БД — кэш»](../db-cache-consistency/index.md), [ключи и теги](../keys-and-tags/index.md),
[Laravel Cache](../laravel-cache/index.md), [многоуровневый кэш](../multi-level/index.md),
[эксплуатация](../operations/index.md).

## См. также

- [Раздел «Caching»](../index.md) — карта раздела и выбор страницы по задаче.
- [Кэши вне приложения](../system-level/index.md) — браузер, CDN, reverse proxy.
- [Redis: память и вытеснение](../../../databases/nosql/key-value/redis/memory-and-eviction/index.md).
