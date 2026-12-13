# WAL и репликация в PostgreSQL

Write-Ahead Log — журнал, в который изменение попадает раньше, чем в файлы данных. На нём держатся три вещи:
восстановление после сбоя, физическая репликация и логическая репликация. Общая теория репликации (топологии,
sync/async) — в [scaling/replication](../../../scaling/replication/index.md); здесь — как это устроено и
настраивается в PostgreSQL. Параметры сверены с документацией PostgreSQL 19 (актуальная с 19 ноября 2026), примеры
выполнены на 18.6.

## WAL и checkpoint

При `COMMIT` сервер дожидается записи WAL на диск (`fsync`), а изменённые страницы данных остаются в памяти и
записываются позже. Позиция в журнале — LSN (`0/51006000`); журнал лежит в `pg_wal` сегментами по 16 MB.

```sql
SELECT pg_current_wal_lsn(), pg_walfile_name(pg_current_wal_lsn());
```

Checkpoint сбрасывает все грязные страницы на диск и фиксирует точку, с которой начнётся восстановление после
сбоя. WAL старше этой точки для crash recovery уже не нужен.

| Параметр | По умолчанию | Смысл |
|---|---|---|
| `checkpoint_timeout` | 5 min | максимум между автоматическими checkpoint |
| `max_wal_size` | 1 GB | мягкий лимит WAL; при приближении к нему checkpoint запускается досрочно |
| `min_wal_size` | 80 MB | столько сегментов переиспользуется, а не удаляется |
| `checkpoint_completion_target` | 0.9 | запись размазывается на эту долю интервала |
| `checkpoint_warning` | 30 s | предупреждение в лог, если checkpoint по объёму WAL идут чаще |
| `full_page_writes` | on | первая правка страницы после checkpoint пишет в WAL страницу целиком |
| `wal_compression` | off | сжатие полных образов страниц (`pglz`, `lz4`, `zstd`) |

Из-за `full_page_writes` частые checkpoint увеличивают объём WAL: чем чаще checkpoint, тем больше страниц
пишется целиком. Поэтому на нагруженной записи checkpoint должны идти по времени, а не по объёму. Проверка:

```sql
SELECT num_timed, num_requested, num_done, write_time, sync_time, buffers_written
FROM pg_stat_checkpointer;
```

Если `num_requested` растёт сопоставимо с `num_timed` или в логе есть предупреждения `checkpoint_warning`,
`max_wal_size` мал для этой нагрузки. Цена увеличения — место на диске и более долгое восстановление после сбоя.
В логе каждый checkpoint описан одной строкой (`log_checkpoints` включён по умолчанию):

```text
LOG:  checkpoint complete: wrote 2050 buffers (12.5%), wrote 1 SLRU buffers; 0 WAL file(s) added, 0 removed,
      1 recycled; write=0.007 s, sync=0.001 s, total=0.007 s; sync files=22, longest=0.001 s, average=0.001 s;
      distance=239043 kB, estimate=467320 kB; lsn=0/5E970D90, redo lsn=0/5E970D38
```

`distance` — сколько WAL накопилось с прошлого checkpoint; большие `sync` и `longest` указывают на медленный диск.

`synchronous_commit` определяет, чего ждёт `COMMIT`:

| Значение | Локальная запись на диск | Реплика записала на диск | Реплика применила (видно запросам) |
|---|---|---|---|
| `off` | не ждёт | | |
| `local` | да | | |
| `remote_write` | да | получила, без fsync | |
| `on` (по умолчанию) | да | да | |
| `remote_apply` | да | да | да |

Колонки про реплику работают, только если задан `synchronous_standby_names`; без него `remote_*` и `local` ведут
себя как `on`. `off` — не то же самое, что `fsync = off`: при сбое теряются последние подтверждённые транзакции
(до трёх `wal_writer_delay`, то есть до 600 ms), но база остаётся целой. Параметр можно менять на транзакцию
(`SET LOCAL synchronous_commit = off`) — например, для записи некритичных логов.

## Потоковая (физическая) репликация

Реплика получает поток WAL и применяет его побайтно: она идентична primary, включает все базы кластера, доступна
только на чтение и должна быть той же мажорной версии. На primary нужны `wal_level = replica` (по умолчанию),
роль с правом `REPLICATION` и запись `replication` в `pg_hba.conf`. Создание реплики:

```bash
psql -h primary -c "SELECT pg_create_physical_replication_slot('standby1')"
pg_basebackup -h primary -U replicator -D /var/lib/postgresql/data -R -X stream -S standby1 -c fast
```

`-R` создаёт файл `standby.signal` и записывает `primary_conninfo` и `primary_slot_name` в
`postgresql.auto.conf`; после старта сервер работает в режиме standby. Состояние на primary:

```sql
SELECT application_name, state, sync_state, sent_lsn, write_lsn, flush_lsn, replay_lsn,
       write_lag, flush_lag, replay_lag
FROM pg_stat_replication;
```

```text
application_name | standby1
state            | streaming
sync_state       | async
sent_lsn         | 0/51000000
replay_lsn       | 0/51000000
write_lag        | 00:00:00.000063
flush_lag        | 00:00:00.000063
replay_lag       | 00:00:00.000063
```

### Каскадные реплики

Реплика может сама раздавать WAL другим репликам: primary → реплика A → реплики B и C. Так снижают число
подключений walsender к primary и трафик между площадками (через канал идёт один поток, а не по потоку на
каждую реплику удалённого дата-центра). На промежуточной реплике должны быть включены `hot_standby` и
`max_wal_senders` (оба включены по умолчанию) и разрешена репликация в `pg_hba.conf`; нижестоящая реплика
указывает её в `primary_conninfo`:

```bash
psql -h replica-a -c "SELECT pg_create_physical_replication_slot('standby_b')"
pg_basebackup -h replica-a -U replicator -D /var/lib/postgresql/data -R -X stream -S standby_b -c fast
```

- Каскадная репликация всегда асинхронная: `synchronous_standby_names` действует только на реплики, подключённые
  напрямую к primary. Нижний уровень нельзя сделать синхронным.
- Отставание складывается по цепочке. `pg_stat_replication` на primary показывает только прямые реплики;
  нижестоящие видны в `pg_stat_replication` промежуточной. Сквозной lag измеряют на самой реплике
  (`now() - pg_last_xact_replay_timestamp()`), а не на primary.
- Промежуточная реплика передаёт дальше и WAL, полученный по потоку, и восстановленный из архива, поэтому обрыв
  её соединения с primary не останавливает нижестоящие, пока есть архив.
- `hot_standby_feedback` пробрасывается вверх по всей цепочке: долгий запрос на реплике третьего уровня держит
  горизонт xmin на primary (см. [mvcc](../mvcc/index.md)).
- Отказ промежуточной реплики отрезает всё, что под ней: нижестоящие нужно переключить на другой источник
  (изменить `primary_conninfo` и выполнить reload). При повышении вышестоящей реплики до primary нижестоящие
  продолжают получать поток с неё, если `recovery_target_timeline = 'latest'` (значение по умолчанию).
- Слоты на промежуточной реплике создаются на ней самой и с primary не связаны.

В Patroni цепочку задаёт тег узла `replicatefrom: <имя узла>`; каскадные узлы обычно помечают `nofailover: true`,
чтобы кандидатом в primary не стала отстающая реплика.

## Lag: как измерять

Отставание складывается из четырёх позиций: записано на primary → отправлено (`sent_lsn`) → записано на диск
реплики (`flush_lsn`) → применено (`replay_lsn`). В байтах, на primary:

```sql
SELECT application_name,
       pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), sent_lsn)) AS not_sent,
       pg_size_pretty(pg_wal_lsn_diff(sent_lsn, replay_lsn)) AS not_replayed
FROM pg_stat_replication;
```

Большой `not_sent` — primary или сеть не успевают отправлять; большой `not_replayed` при нулевом `not_sent` —
реплика не успевает применять (применение WAL однопоточное, либо его держит конфликт с запросом). Во времени,
на реплике:

```sql
SELECT CASE WHEN pg_last_wal_receive_lsn() = pg_last_wal_replay_lsn() THEN interval '0'
            ELSE now() - pg_last_xact_replay_timestamp() END AS replay_delay;
```

Ловушки измерения:

- `now() - pg_last_xact_replay_timestamp()` без проверки LSN растёт на простаивающей системе: записи нет, и
  «отставание» равно времени с последней транзакции.
- `write_lag` / `flush_lag` / `replay_lag` в `pg_stat_replication` — время, а не прогноз догоняния; на простое они
  становятся `NULL`. В мониторинге нужно явно решить, чем считать `NULL`.
- Отключённая реплика пропадает из `pg_stat_replication`. Алерт нужен и на число строк в представлении, и на
  состояние слотов.

Чтение с реплики сразу после записи может вернуть старые данные даже при синхронной репликации: `on` гарантирует,
что WAL дошёл до диска реплики, но не что он применён. Варианты: читать свои записи с primary, включить
`remote_apply` для критичных транзакций, либо дождаться нужного LSN на реплике (в PostgreSQL 19 для этого
появилась команда `WAIT`).

Запросы на реплике могут отменяться из-за конфликта с применением WAL (primary вычистил версии строк, которые ещё
нужны запросу на реплике). `max_standby_streaming_delay` (30 s) — сколько применение ждёт запрос;
`hot_standby_feedback = on` запрещает primary вычищать такие версии ценой bloat на нём. Счётчики отмен — в
`pg_stat_database_conflicts` на реплике.

## Синхронная репликация

```text
synchronous_standby_names = 'ANY 1 (standby1, standby2)'
```

`FIRST n (...)` — ждать подтверждения от первых n реплик по списку, `ANY n (...)` — от любых n (кворум). Имена —
это `application_name` из `primary_conninfo`. Что важно понимать до включения:

- Каждый `COMMIT` на запись становится дольше минимум на сетевой round trip до реплики.
- Если синхронных реплик меньше, чем требуется, коммиты зависают до их появления. Одна синхронная реплика без
  запасной делает доступность записи хуже, чем без репликации; минимум — две реплики и `ANY 1`.
- Гарантия — «клиент не получил подтверждения, пока WAL не оказался на реплике». Транзакция, зависшая в ожидании
  реплики, локально уже записана: после рестарта primary она окажется закоммиченной.

## Логическая репликация

Передаёт не байты страниц, а изменения строк (publication → subscription). Позволяет реплицировать часть таблиц,
между разными мажорными версиями, в базу со своими индексами и дополнительными таблицами. Типичные применения —
обновление мажорной версии с минимальным простоем, выгрузка в аналитику, CDC (см.
[debezium](../../../change-data-capture/debezium/index.md)).

На источнике (до PostgreSQL 18 включительно нужен `wal_level = logical` и рестарт; в PostgreSQL 19 сервер с
`wal_level = replica` включает логическое декодирование сам при необходимости, фактический уровень показывает
`effective_wal_level`):

```sql
CREATE PUBLICATION accounts_pub FOR TABLE accounts;
```

На приёмнике (таблица должна уже существовать — схема не переносится):

```sql
CREATE SUBSCRIPTION accounts_sub
    CONNECTION 'host=primary dbname=demo user=replicator'
    PUBLICATION accounts_pub;
SELECT subname, received_lsn, latest_end_lsn, latest_end_time FROM pg_stat_subscription;
```

Подписка создаёт на источнике логический слот, копирует текущие данные таблицы и дальше применяет изменения в
порядке коммитов. Ограничения, о которые спотыкаются:

- DDL не реплицируется. Изменения схемы применяют вручную на обеих сторонах; добавляющие изменения — сначала на
  приёмнике.
- Значения sequence не реплицируются непрерывно: перед переключением их нужно синхронизировать (в PostgreSQL 19 —
  `ALTER SUBSCRIPTION ... REFRESH SEQUENCES`).
- Для `UPDATE` и `DELETE` таблице нужен replica identity (по умолчанию — primary key). Без него публикуемая
  таблица отвечает ошибкой: `cannot update table "nopk" because it does not have a replica identity and publishes
  updates`.
- Large objects, представления и materialized views не реплицируются.
- Ошибка применения (например, конфликт уникальности на приёмнике) останавливает подписку, а слот на источнике
  продолжает копить WAL. Счётчики ошибок — в `pg_stat_subscription_stats`.

### Логическое декодирование для CDC: pgoutput, heartbeat, снапшоты

Содержимое WAL в поток изменений строк превращает output plugin слота. `pgoutput` — встроенный плагин, которым
пользуется сама логическая репликация (PostgreSQL 10+): ставить ничего не нужно, набор таблиц и операций задаёт
publication. Альтернативы — внешние расширения (`decoderbufs` от Debezium, `wal2json`), которые нужно
устанавливать на сервер; в управляемых БД их часто нет. У Debezium 3.7 значение `plugin.name` по умолчанию —
`decoderbufs`, поэтому `pgoutput` указывают явно:

```properties
plugin.name=pgoutput
slot.name=debezium_catalog
publication.name=dbz_catalog
publication.autocreate.mode=filtered
table.include.list=public.outbox,public.debezium_heartbeat
heartbeat.interval.ms=10000
heartbeat.action.query=INSERT INTO public.debezium_heartbeat (id, ts) VALUES (1, now()) ON CONFLICT (id) DO UPDATE SET ts = excluded.ts
signal.data.collection=public.debezium_signal
slot.failover=true
```

- `publication.autocreate.mode`: `all_tables` (по умолчанию) создаёт publication `FOR ALL TABLES` — для этого
  нужны права суперпользователя, а в поток попадают все таблицы; `filtered` — только таблицы из фильтров
  коннектора; `disabled` — publication создаёт администратор заранее, коннектору хватает `REPLICATION` и
  `SELECT`; `no_tables` — пустая publication, когда нужны только сообщения `pg_logical_emit_message`.
- Посмотреть поток без коннектора: `SELECT * FROM pg_logical_slot_peek_binary_changes('slot', NULL, NULL,
  'proto_version', '1', 'publication_names', 'dbz_catalog')` — `pgoutput` отдаёт двоичный протокол, читаемого
  текста, как у `test_decoding`, не будет.

**Heartbeat для малонагруженной базы.** Слот продвигает `restart_lsn`, только когда потребитель подтверждает
полученные изменения. WAL общий на весь кластер, а слот привязан к одной базе: если в отслеживаемых таблицах
тихо, а соседняя база или неотслеживаемые таблицы активно пишут, потребителю нечего подтверждать, слот стоит на
месте и удерживает весь чужой WAL — `retained_wal` растёт при живом и подключённом коннекторе.
`heartbeat.interval.ms` (по умолчанию 0 — выключено) заставляет коннектор периодически подтверждать позицию, а
`heartbeat.action.query` — писать в служебную таблицу, чтобы в потоке гарантированно появлялось изменение из
своей базы. Таблица heartbeat должна входить в publication, иначе запись до коннектора не дойдёт.

```sql
CREATE TABLE debezium_heartbeat (id int PRIMARY KEY, ts timestamptz NOT NULL);
```

**Снапшоты.** При первом запуске (`snapshot.mode=initial`, по умолчанию) коннектор читает все таблицы целиком в
одной транзакции и только потом переходит к потоку. На большой таблице это часы: транзакция держит горизонт
xmin, слот копит WAL, а прерванный снапшот начинается заново. Инкрементальный снапшот решает обе проблемы:
таблица читается кусками по первичному ключу (`incremental.snapshot.chunk.size`, 1024 строки), параллельно с
чтением WAL, с продолжением после рестарта; пересечения куска с потоковыми событиями коннектор устраняет сам.
Его запускают сигналом — строкой в таблице, названной в `signal.data.collection`:

```sql
CREATE TABLE debezium_signal (id varchar(42) PRIMARY KEY, type varchar(32) NOT NULL, data varchar(2048));

INSERT INTO debezium_signal (id, type, data)
VALUES ('reindex-2026-12-13', 'execute-snapshot',
        '{"data-collections": ["public.products"], "type": "incremental"}');
```

Так же перечитывают одну таблицу после добавления её в фильтр или после потери событий — без остановки потока и
пересоздания слота. Таблица сигналов должна входить в publication. При `read.only=true` (PostgreSQL 13+)
коннектор обходится без записи в неё и принимает сигналы по другим каналам, например из топика Kafka.

Чтение потока со стороны приложения, включая сообщения `pg_logical_emit_message`, — в
[outbox](../../../../distributed-systems/distributed-transactions/outbox/index.md).

## Слоты и переполнение диска

Replication slot гарантирует, что primary не удалит WAL, который потребитель ещё не получил. Обратная сторона:
если потребитель исчез (реплику выключили, подписка сломалась, Debezium остановили), WAL копится без ограничения,
пока в `pg_wal` не кончится место и primary не остановится. По умолчанию ограничения нет:
`max_slot_wal_keep_size = -1`.

```sql
SELECT slot_name, slot_type, active, wal_status,
       pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)) AS retained_wal,
       pg_size_pretty(safe_wal_size) AS safe_wal_size, inactive_since, invalidation_reason
FROM pg_replication_slots
ORDER BY pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn) DESC;
```

```text
 slot_name | active | wal_status | retained_wal
 standby1  | f      | reserved   | 217 MB
```

- `wal_status`: `reserved` — в пределах `max_wal_size`; `extended` — лимит превышен, WAL удерживается;
  `unreserved` — слот уже не удерживает нужный WAL, он будет удалён на ближайшем checkpoint; `lost` — слот
  непригоден, реплику нужно пересоздавать.
- `max_slot_wal_keep_size` ограничивает объём, удерживаемый слотами. Выбор такой: потерять реплику или потерять
  primary; почти всегда правильнее первое, поэтому лимит стоит задать.
- `idle_replication_slot_timeout` (с PostgreSQL 18) инвалидирует слоты, неактивные дольше заданного времени;
  по умолчанию выключен.
- Неактивный слот держит ещё и горизонт xmin, то есть мешает [vacuum](../vacuum/index.md).
- Алерты: `active = false` дольше нескольких минут, рост `retained_wal`, `wal_status <> 'reserved'`.
- При failover логические слоты на новый primary сами не переезжают. С PostgreSQL 17 их можно синхронизировать на
  реплику (слот с `failover = true`, `sync_replication_slots = on` на реплике).

Ненужный слот удаляют: `SELECT pg_drop_replication_slot('standby1')`.

## Failover и Patroni

PostgreSQL умеет повысить реплику (`pg_ctl promote` или `SELECT pg_promote()`), но не умеет главного: обнаружить
отказ primary, выбрать реплику, переключить клиентов и не дать старому primary продолжить принимать запись
(fencing, STONITH). Документация прямо говорит, что для этого нужны внешние средства. После переключения старый
primary возвращают в кластер репликой — пересозданием или через `pg_rewind`.

Patroni — самый распространённый такой инструмент: агент рядом с каждым экземпляром PostgreSQL хранит состояние
кластера и ключ лидера в распределённом хранилище (etcd, Consul, ZooKeeper или Kubernetes API). Кто держит ключ,
тот primary; не смог продлить ключ — понижает себя сам. На уровне решений важно:

- По умолчанию репликация асинхронная, и при failover теряются транзакции, не дошедшие до реплики. Потерю
  ограничивает `maximum_lag_on_failover`: реплика, отставшая сильнее, не будет повышена.
- `synchronous_mode: on` — Patroni сам управляет `synchronous_standby_names` и не повысит реплику, про которую не
  уверен, что на ней есть все подтверждённые транзакции. Если синхронной реплики нет, primary продолжает принимать
  запись без гарантии; `synchronous_mode_strict` вместо этого останавливает запись.
- Клиентам нужен способ найти текущий primary: HAProxy с проверкой через REST API Patroni, либо несколько хостов в
  строке подключения с `target_session_attrs=read-write`.
- Плановое переключение (`patronictl switchover`) стоит делать регулярно: это единственная проверка, что failover
  сработает, когда понадобится.
- На момент написания Patroni 4.1.5 заявляет поддержку PostgreSQL по 18 включительно — совместимость с новой
  мажорной версией нужно проверять до обновления.

Резервные копии репликация не заменяет: ошибочный `DELETE` реплицируется так же быстро, как правильный. Нужны
базовые копии и архив WAL для восстановления на момент времени (PITR) — см.
[резервное копирование PostgreSQL](../../../../infrastructure/backup-recovery/postgresql/index.md).

## Источники

- [Reliability and the Write-Ahead Log: WAL Configuration](https://www.postgresql.org/docs/current/wal-configuration.html)
- [Server Configuration: Write Ahead Log](https://www.postgresql.org/docs/current/runtime-config-wal.html)
- [Server Configuration: Replication](https://www.postgresql.org/docs/current/runtime-config-replication.html)
- [Log-Shipping Standby Servers](https://www.postgresql.org/docs/current/warm-standby.html)
- [Failover](https://www.postgresql.org/docs/current/warm-standby-failover.html)
- [pg_replication_slots](https://www.postgresql.org/docs/current/view-pg-replication-slots.html)
- [Logical Replication: Restrictions](https://www.postgresql.org/docs/current/logical-replication-restrictions.html)
- [Logical Decoding Output Plugins](https://www.postgresql.org/docs/current/logicaldecoding-output-plugin.html)
- [Debezium connector for PostgreSQL — Debezium 3.7](https://debezium.io/documentation/reference/stable/connectors/postgresql.html)
- [Patroni: Tags](https://patroni.readthedocs.io/en/latest/yaml_configuration.html#tags)
- [Patroni: Replication modes](https://patroni.readthedocs.io/en/latest/replication_modes.html)
