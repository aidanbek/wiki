# Database Load Balancing

Кто-то должен решить, на какой узел уйдёт запрос: запись — на primary, чтение — куда можно. Решать может клиентская
библиотека, приложение или прокси.

| Где | Что умеет | Чего не умеет |
|---|---|---|
| libpq, несколько хостов | найти primary или реплику при подключении | разделить чтение и запись внутри соединения |
| Laravel `read`/`write` | отправить `SELECT` на реплику | знать об отставании реплики |
| HAProxy и проверка роли | один адрес для primary, другой для реплик | разбирать SQL |
| Pgpool-II, PgCat и подобные | разделять запросы сами | ошибаются на функциях с побочным эффектом |
| PgBouncer | пул соединений | чтение и запись не разделяет |

## Строка подключения с несколькими хостами

```text
postgresql://app@db1,db2,db3/shop?target_session_attrs=read-write&connect_timeout=2
```

libpq перебирает хосты по порядку и берёт первый подходящий.

| `target_session_attrs` | Подходит |
|---|---|
| `any` (по умолчанию) | любой |
| `read-write` | принимает запись |
| `read-only` | не принимает запись |
| `primary` | не в режиме восстановления |
| `standby` | реплика |
| `prefer-standby` | реплика, а если её нет — любой |

- После failover новое подключение само найдёт новый primary. Уже открытые соединения нужно пересоздать.
- `load_balance_hosts=random` меняет порядок перебора (PostgreSQL 16+). Для чтения берут вместе с `prefer-standby`.
- `connect_timeout` обязателен: без него недоступный хост задержит подключение надолго.
- Выбор делается один раз при подключении. Соединение, живущее часами, новую реплику не заметит.

## Laravel

```php
'pgsql' => [
    'driver' => 'pgsql',
    'read' => ['host' => ['10.0.0.2', '10.0.0.3']],
    'write' => ['host' => ['10.0.0.1']],
    'sticky' => true,
    'database' => env('DB_DATABASE'),
    'username' => env('DB_USERNAME'),
    'password' => env('DB_PASSWORD'),
],
```

Хосты перемешиваются, при ошибке подключения пробуется следующий. Каждый под держит уже два соединения: на чтение и на
запись.

### Что делает `sticky`

Реплика с искусственным отставанием 3 секунды, вставка и сразу `count()`:

| | Результат |
|---|---|
| `sticky => false` | 0 строк |
| `sticky => true` | своя строка видна |
| внутри `DB::transaction()` | всегда primary |
| `->useWritePdo()` | primary для одного запроса |

Где он не спасает:

- **Следующий запрос.** После `POST` и редиректа страница читает с реплики. В Laravel 13 есть middleware
  `PreventStaleDatabaseReads`: он запоминает время записи в сессии и 2 секунды направляет чтение на primary, срок меняет
  `PreventStaleDatabaseReads::for(5)`. API без сессии он не поможет.
- **Другой процесс.** Задание очереди прочитает реплику, которая ещё не догнала. Нужны `afterCommit` и чтение с primary.
- **Очередь, обратный эффект.** Воркер между заданиями флаг не сбрасывает: после первой записи он читает только с primary.
  Реплика простаивает, и это незаметно. Сброс включает `Worker::$flushStickyConnections = true`.
- **Сырой `INSERT ... RETURNING` через `DB::select()`** уходит на реплику и падает с
  `cannot execute INSERT in a read-only transaction`. `DB::selectFromWriteConnection()` выполнит его, но `sticky` не
  включит. Обычные `insert()` и `create()` работают правильно.
- **Чтение перед решением.** Проверку остатка или прав делают на primary, даже если ничего ещё не писали.

### Laravel и `target_session_attrs`

Отдельного ключа в конфигурации нет. libpq читает переменную окружения:

```bash
DB_HOST=db1,db2
PGTARGETSESSIONATTRS=read-write
```

Она действует на все соединения процесса, включая `read`. Поэтому подходит, когда разделения чтения нет, а нужен только
автоматический поиск primary.

## Дождаться реплики

В PostgreSQL 19 можно попросить реплику догнать конкретную запись:

```sql
SELECT pg_current_wal_insert_lsn();

WAIT FOR LSN '0/042029A0' WITH (TIMEOUT '500ms', NO_THROW);
```

Первая команда — на primary после фиксации, вторая — на реплике перед чтением. Ответ `success` — данные видны, `timeout` —
читать с primary. С репликой, отстающей на 3 секунды, команда ждала 2,9 с и вернула свежую строку. На версиях до 19
сравнивают `pg_last_wal_replay_lsn()` сами.

## Отстающие реплики

Проверка «порт открыт» пропустит реплику, отставшую на час. В проверку добавляют
[отставание](../../relational/postgres/wal-and-replication/index.md) и убирают узел при превышении порога. Если отстали все,
нужно заранее решить: читать старое, читать с primary или отвечать ошибкой. Переключение всего чтения на primary может его
уронить, поэтому долю ограничивают.

DNS вместо балансировщика — худший вариант: PHP-FPM переподключается часто, а Go-пул держит старый адрес, пока живо
соединение.

## Проверка примеров

Primary и реплика PostgreSQL 19 с `recovery_min_apply_delay=3s`: режимы libpq через `psql` и PDO, недоступный первый хост,
`sticky`, `WAIT FOR LSN`. Laravel 13.49. Middleware и сброс в воркере проверены по исходному коду. HAProxy, Pgpool-II и PgCat
не запускались.

## См. также

- [Eventual consistency](../../../distributed-systems/consistency/eventual-consistency/index.md) — чтение своих записей.
- [Connection pooling](../../performance/connection-pooling/index.md).
- [Load balancers](../../../infrastructure/networking/load-balancers/index.md) — балансировка HTTP.

## Источники

- [PostgreSQL: Connection Strings](https://www.postgresql.org/docs/current/libpq-connect.html)
- [Laravel 13: Read and Write Connections](https://laravel.com/docs/13.x/database#read-and-write-connections)
