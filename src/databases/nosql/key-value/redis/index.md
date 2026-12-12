# Redis

In-memory key-value store с опциональной персистентностью. Отличается богатым набором структур данных, что делает его
не только кэшем, но и брокером/координатором.

## Структуры и возможности

- Типы: strings, lists, sets, sorted sets, hashes, streams, bitmaps, HyperLogLog, geo; с Redis 8 в ядре также JSON,
  time series, вероятностные структуры, Query Engine (бывший Redis Stack) и vector sets.
- Pub/sub, транзакции (MULTI/EXEC), Lua-скрипты, TTL/expire, atomic-операции.
- Single-threaded модель команд (но очень быстрая; сетевой I/O можно вынести в потоки — `io-threads`, по умолчанию
  выключено), репликация, Redis Cluster, persistence (RDB/AOF).

## Use cases

- Кэш, сессии, rate limiting, очереди/стримы, лидерборды (sorted sets), distributed locks, real-time аналитика.

## Подводные камни

- Данные в памяти — следить за объёмом и eviction-политикой (maxmemory-policy).
- Персистентность не равна durability БД; cluster имеет ограничения по multi-key операциям (см. [memcached](../memcached/index.md) как более
  простой кэш).
- Лицензия: до 7.2 — BSD, с 7.4 — RSALv2/SSPLv1, с Redis 8 добавлена AGPLv3; BSD-вариант — Valkey.
