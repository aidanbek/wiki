# Caching

Кэш — копия данных ближе к потребителю, чем их источник. За скорость платят устарелостью, памятью и вторым местом,
где данные могут разойтись с первым. Раздел устроен в три слоя: понятия (стратегии, инвалидация, вытеснение),
кэши вне приложения (браузер, CDN, прокси) и прикладные страницы под PHP/Laravel и Redis с кодом и сценариями
отказа.

## Уровни кэша

Запрос проходит уровни сверху вниз; ответ, найденный выше, до нижних не доходит.

| Уровень | Что хранит | Чем управляется | Инвалидация | Страница |
|---|---|---|---|---|
| браузер | ответы для одного пользователя | `Cache-Control`, валидаторы | только сменой URL или истечением | [browser cache](system-level/browser-cache/index.md) |
| CDN | общие ответы на границе сети | `s-maxage`, `CDN-Cache-Control`, правила CDN | API сброса, surrogate keys | [CDN](system-level/cdn/index.md) |
| reverse proxy | общие ответы перед приложением | `proxy_cache_*`, VCL, заголовки ответа | TTL, purge, ban | [reverse proxy](system-level/reverse-proxy/index.md) |
| процесс приложения | код, конфигурация, справочники | OPcache, APCu, память воркера Octane | рестарт, TTL, поколение ключа | [локальный уровень](multi-level/index.md) |
| общий кэш приложения | результаты запросов, собранные объекты | Redis через `Cache` | удаление после коммита, теги, поколения | [Laravel Cache](laravel-cache/index.md) |
| СУБД | страницы таблиц и индексов, готовые выборки | `shared_buffers`, материализованные представления | автоматически; `REFRESH` | [кэширование в БД](../../databases/performance/caching/index.md) |

Устарелость уровней складывается: значение, прошедшее CDN, локальный кэш и Redis, может быть старым на сумму их
TTL (разбор — в [многоуровневом кэше](multi-level/index.md)).

## Что читать при какой задаче

| Задача | Страница |
|---|---|
| решить, нужен ли кэш вообще, и посчитать выгоду | [эксплуатация: кэшировать или нет](operations/index.md) |
| выбрать схему чтения и записи | [стратегии](concepts/cache-strategies/index.md) |
| после записи в БД читается старое значение | [согласованность «БД — кэш»](db-cache-consistency/index.md) |
| всплеск нагрузки на БД при истечении ключа или после выкладки | [cache stampede](cache-stampede/index.md), [thundering herd](../../infrastructure/resilience/thundering-herd/index.md) |
| изменился товар, нужно сбросить десятки ключей и страниц | [ключи, версии, теги](keys-and-tags/index.md) |
| подобрать TTL | [TTL](concepts/invalidation/ttl/index.md) |
| отдавать устаревшее, пока идёт пересчёт | [SWR](concepts/invalidation/swr/index.md), [`Cache::flexible`](cache-stampede/index.md) |
| `remember`, `flexible`, `lock`, `memo`, отказ хранилища | [Laravel Cache](laravel-cache/index.md) |
| убрать сетевой вызов в Redis для справочников | [локальный уровень и L1 + L2](multi-level/index.md) |
| низкий hit ratio, вытеснения, hot key, big key, прогрев | [метрики и эксплуатация](operations/index.md) |
| выбрать `maxmemory-policy` | [вытеснение](concepts/replacement/index.md), [Redis: память и вытеснение](../../databases/nosql/key-value/redis/memory-and-eviction/index.md) |
| расставить `Cache-Control` для статики, API и личных страниц | [HTTP-кэширование](system-level/http-caching/index.md) |
| закэшировать ответы на nginx или Varnish | [reverse proxy](system-level/reverse-proxy/index.md) |
| тяжёлая агрегация в PostgreSQL | [материализованные представления](../../databases/performance/caching/materialized-views/index.md) |

## Карта раздела

**Понятия** — [concepts](concepts/index.md):

- [Стратегии](concepts/cache-strategies/index.md): [cache-aside](concepts/cache-strategies/cache-aside/index.md),
  [read-through](concepts/cache-strategies/read-through/index.md),
  [write-through](concepts/cache-strategies/write-through/index.md),
  [write-behind](concepts/cache-strategies/write-back/index.md),
  [write-around](concepts/cache-strategies/write-around/index.md).
- [Инвалидация](concepts/invalidation/index.md): [TTL](concepts/invalidation/ttl/index.md),
  [purge](concepts/invalidation/purge/index.md), [ban](concepts/invalidation/ban/index.md),
  [SWR](concepts/invalidation/swr/index.md), [refresh](concepts/invalidation/refresh/index.md).
- [Вытеснение](concepts/replacement/index.md): [LRU](concepts/replacement/lru/index.md),
  [LFU](concepts/replacement/lfu/index.md), [FIFO](concepts/replacement/fifo/index.md),
  [random](concepts/replacement/random/index.md).

**Кэши вне приложения** — [system-level](system-level/index.md):

- [HTTP-кэширование](system-level/http-caching/index.md) — правила, общие для трёх следующих страниц.
- [Браузер](system-level/browser-cache/index.md), [CDN](system-level/cdn/index.md),
  [reverse proxy](system-level/reverse-proxy/index.md).

**Прикладные страницы:**

- [Cache stampede](cache-stampede/index.md) — jitter, блокировка, `Cache::flexible`, XFetch.
- [Согласованность «БД — кэш»](db-cache-consistency/index.md) — порядок операций, гонки, инвалидация после
  коммита.
- [Ключи, версии и групповая инвалидация](keys-and-tags/index.md) — состав ключа, поколения, теги, surrogate
  keys.
- [Laravel Cache](laravel-cache/index.md) — хранилища, методы, ловушки `remember`.
- [Локальный уровень и многоуровневый кэш](multi-level/index.md) — OPcache, APCu, Octane, L1 + L2.
- [Метрики и эксплуатация](operations/index.md) — что измерять, penetration, avalanche, hot key, прогрев.

## Redis как хранилище кэша

Устройство самого Redis описано в разделе базы данных, здесь на него только ссылки:

- [Память и вытеснение](../../databases/nosql/key-value/redis/memory-and-eviction/index.md) — `maxmemory`,
  политики, приближённые LRU и LFU, истечение TTL, hit ratio.
- [Redis в Laravel](../../databases/nosql/key-value/redis/laravel/index.md) — соединения, префиксы,
  сериализация, как хранятся теги и `flexible`.
- [Распределённые блокировки](../../databases/nosql/key-value/redis/distributed-locks/index.md) — `SET NX PX`,
  `Cache::lock`, границы применимости.
- [Команды и атомарность](../../databases/nosql/key-value/redis/commands-and-atomicity/index.md) — большие
  ключи, Lua, pipeline.
- [Персистентность](../../databases/nosql/key-value/redis/persistence/index.md) и
  [репликация](../../databases/nosql/key-value/redis/replication-and-cluster/index.md) — что теряется при
  рестарте и переключении.
- [Pub/Sub и Streams](../../databases/nosql/key-value/redis/pubsub-and-streams/index.md) — рассылка инвалидации
  локальным кэшам.

## Четыре вопроса до того, как кэшировать

1. **Какая устарелость допустима** и кто её заметит. Без ответа нельзя выбрать ни TTL, ни способ инвалидации.
2. **Как значение узнаёт об изменении источника**: по времени, по событию, по версии в ключе.
3. **Что происходит при промахе под нагрузкой** — один пересчёт или сотня одновременных.
4. **Что происходит, когда кэша нет**: Redis недоступен, пуст после рестарта, ключи вытеснены. Система, которая
   без кэша не выдерживает штатной нагрузки, зависит от него как от основного хранилища.

## См. также

- [Thundering herd](../../infrastructure/resilience/thundering-herd/index.md) — общий случай эффекта, частным
  случаем которого является cache stampede.
- [Кэширование в БД](../../databases/performance/caching/index.md) — буферный кэш, материализованные
  представления, кэш результатов запросов.
- [LRU-кэш как структура данных](../algorithms/data-structures/advanced/lru-cache.md),
  [фильтр Блума](../algorithms/data-structures/sets/bloom-filters.md).
- [nginx](../../infrastructure/web-servers/nginx/index.md),
  [Traefik](../../infrastructure/web-servers/traefik/index.md).
