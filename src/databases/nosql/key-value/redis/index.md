# Redis

In-memory хранилище структур данных с опциональной персистентностью: строки, списки, множества, sorted sets, хеши,
streams, bitmaps, HyperLogLog, geo. С Redis 8 в ядро входят также JSON, time series, вероятностные структуры,
Query Engine (бывший Redis Stack) и vector sets. Команды исполняет один поток, поэтому каждая команда атомарна, а
любая медленная команда останавливает всех клиентов. Сетевой ввод-вывод можно вынести в потоки (`io-threads`, по
умолчанию выключено) — на исполнение команд это не влияет.

Типичные роли в Laravel-сервисе — кэш, сессии, блокировки, rate limiting и очереди. У этих ролей противоположные
требования к вытеснению и персистентности, и большинство аварий с Redis происходит оттого, что они живут в одном
инстансе с одной настройкой.

Актуальные версии на декабрь 2026: Redis Open Source 8.12 (8.12.0 вышел в ноябре 2026, последний патч — 8.12.2) и
Valkey 9.2 (9.2.0 — 18 ноября 2026, последний патч — 9.2.2). Подстраницы сверены с документацией redis.io,
`redis.conf` версии 8.12.2, `valkey.conf` версии 9.2.2 и документацией Laravel 13.x. Команды на стенде не
запускались: вывод в примерах взят из документации.

## Подстраницы

- [Память и вытеснение](memory-and-eviction/index.md) — `maxmemory`, все политики `maxmemory-policy`, приближённые
  LRU/LFU/LRM, истечение TTL, hit ratio, фрагментация, почему кэш и очереди не живут в одном инстансе.
- [Персистентность](persistence/index.md) — RDB и AOF, `appendfsync` и окно потери, fork и copy-on-write,
  multi-part AOF, чем это отличается от durability СУБД.
- [Репликация, Sentinel и Cluster](replication-and-cluster/index.md) — асинхронная репликация и потеря
  подтверждённых записей, `WAIT`, `min-replicas-to-write`, слоты и hash tags, `MOVED`/`ASK`, split-brain.
- [Команды и атомарность](commands-and-atomicity/index.md) — большие ключи и блокирующие команды, `SCAN`,
  `UNLINK`, `SLOWLOG`, pipeline, `MULTI`/`EXEC`, `WATCH`, Lua и Functions, rate limiting.
- [Распределённые блокировки](distributed-locks/index.md) — `SET NX PX` с токеном, Redlock и спор вокруг него,
  fencing token, `Cache::lock`, когда брать advisory lock в PostgreSQL.
- [Pub/Sub, списки и Streams](pubsub-and-streams/index.md) — гарантии доставки трёх механизмов и чем они
  отличаются от брокера.
- [Redis в Laravel](laravel/index.md) — соединения, базы и префиксы, `phpredis` и `predis`, кэш и теги,
  `Cache::flexible`, сессии, очереди и Horizon, persistent connections и Octane.

## С чего начать при проблеме

| Симптом | Куда смотреть |
|---|---|
| `OOM command not allowed when used memory > 'maxmemory'` | [память](memory-and-eviction/index.md): политика `noeviction` или нет ключей с TTL для `volatile-*` |
| пропадают задачи очереди, блокировки, сессии | [память](memory-and-eviction/index.md): вытеснение `allkeys-*` в общем инстансе; [Laravel](laravel/index.md): `cache:clear` делает `FLUSHDB` |
| hit ratio кэша упал | [память](memory-and-eviction/index.md): `evicted_keys` против `expired_keys` |
| RSS намного больше `used_memory` | [память](memory-and-eviction/index.md): фрагментация |
| периодические всплески latency у всех клиентов | [команды](commands-and-atomicity/index.md): `SLOWLOG`, большие ключи; [персистентность](persistence/index.md): fork и fsync |
| под с Redis убит по памяти во время `BGSAVE` | [персистентность](persistence/index.md): copy-on-write |
| `MISCONF Redis is configured to save RDB snapshots` | [персистентность](persistence/index.md): упал фоновый снимок |
| после рестарта или failover пропали свежие данные | [персистентность](persistence/index.md), [репликация](replication-and-cluster/index.md) |
| `CROSSSLOT`, `MOVED`, `ASK` в ошибках клиента | [cluster](replication-and-cluster/index.md) |
| `BUSY Redis is busy running a script` | [команды](commands-and-atomicity/index.md): Lua дольше порога |
| два воркера выполнили одну «эксклюзивную» операцию | [блокировки](distributed-locks/index.md) |
| задача очереди выполнилась дважды | [Laravel](laravel/index.md) и [Laravel Queues](../../../../languages/php/laravel/queues/index.md): `retry_after` |
| подписчик не получил событие | [Pub/Sub](pubsub-and-streams/index.md): at-most-once |
| память растёт при стабильном числе ключей кэша | [Laravel](laravel/index.md): теги кэша и метаданные Horizon |

## Особенности, которые определяют эксплуатацию

- Все данные в RAM. Ёмкость планируется по памяти с запасом на буферы репликации, AOF и copy-on-write при fork;
  `maxmemory` по умолчанию не ограничен, политика по умолчанию — `noeviction`.
- Один поток команд: `KEYS`, `HGETALL` на большом хеше, `DEL` большого ключа или долгий Lua-скрипт — это пауза для
  всех. Сложность команды нужно знать до того, как она попала в прод.
- Персистентность не равна durability БД. При настройках по умолчанию (`appendonly no`, снимки RDB) потеря — минуты;
  с AOF `everysec` — до секунды-двух; репликация асинхронная, и failover теряет подтверждённые записи. Данные, которые
  нельзя восстановить из другого источника, в Redis не хранят.
- Одна политика вытеснения и одна настройка персистентности на инстанс. Номера баз (`SELECT`) не изолируют ни
  память, ни CPU, ни политику — это только пространства имён, и в Redis Cluster их нет.
- Cluster ограничивает multi-key операции одним слотом; на него нельзя просто «переключить» приложение, которое
  пользовалось номерами баз, транзакциями и Lua по произвольным ключам.
- Блокировка в Redis — это lease с таймаутом, а не мьютекс: она годится, чтобы не делать работу дважды, и не
  годится как единственная защита корректности данных.
- Простой кэш без структур данных и персистентности дешевле держать в [memcached](../memcached/index.md).

## Redis и Valkey

Лицензия Redis: до 7.2 включительно — BSD-3-Clause; 7.4 (Redis Community Edition) — RSALv2 или SSPLv1; с Redis 8
(Redis Open Source) добавлен третий вариант — AGPLv3. Valkey — форк Redis 7.2.4 под BSD-3-Clause, развивается под
Linux Foundation. Протокол и базовые команды совместимы, клиенты (`phpredis`, `predis`) работают с обоими, но
серверы расходятся, и конфиг нельзя переносить вслепую.

| | Redis 8.12 | Valkey 9.2 |
|---|---|---|
| Лицензия | RSALv2 / SSPLv1 / AGPLv3 | BSD-3-Clause |
| JSON, time series, поиск, vector sets | в ядре | нет в ядре (отдельные модули) |
| Политики `allkeys-lrm` / `volatile-lrm` | есть с 8.6 | нет |
| `lazyfree-lazy-*` по умолчанию | `no` | `yes` |
| `repl-backlog-size` по умолчанию | `1mb` | `10mb` |
| Номера баз в cluster-режиме | только база 0 | `cluster-databases` (по умолчанию 1) |
| Журнал медленных команд | `SLOWLOG` | `COMMANDLOG` (`SLOWLOG` оставлен для совместимости) |
| `DELEX`, `INCREX` | с 8.4 и 8.8 | с 9.2 |

Что появилось в Redis 8.x и встречается на подстраницах: `SET ... IFEQ` и `DELEX` (8.4), политики LRM и
обнаружение горячих ключей (8.6), `INCREX` (8.8), семейство `BACKUP` (8.10), защита ключей от вытеснения `BLESS`
и TTL на элементах множества (8.12). TTL на полях хеша (`HEXPIRE`) есть с 7.4.

## См. также

- [Кэширование: концепции](../../../../fundamentals/caching/index.md) — стратегии, инвалидация, вытеснение.
- [Thundering herd](../../../../infrastructure/resilience/thundering-herd/index.md) — cache stampede.
- [Redis Streams](../../../../infrastructure/message-queues/redis-streams/index.md) — stream как очередь событий.
- [Laravel Queues](../../../../languages/php/laravel/queues/index.md) — попытки, таймауты, Horizon.
- [Блокировки PostgreSQL](../../../relational/postgres/locks/index.md) — advisory locks как альтернатива.

## Источники

- [Redis Open Source release notes](https://redis.io/docs/latest/operate/oss_and_stack/stack-with-enterprise/release-notes/redisce/)
- [Redis: What's new](https://redis.io/docs/latest/develop/whats-new/)
- [redis.conf 8.12.2](https://github.com/redis/redis/blob/8.12.2/redis.conf)
- [Redis Licensing Overview](https://redis.io/legal/licenses/)
- [Valkey releases](https://github.com/valkey-io/valkey/releases)
- [valkey.conf 9.2.2](https://github.com/valkey-io/valkey/blob/9.2.2/valkey.conf)
