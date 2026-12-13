# Transactional Outbox

Сервис меняет данные в своей БД и должен сообщить об этом другим — опубликовать событие в брокер. Это две записи
в две разные системы, и общей транзакции у них нет. Outbox сводит задачу к одной локальной транзакции: событие
кладётся в таблицу той же БД вместе с бизнес-изменением, а в брокер его переносит отдельный процесс. SQL ниже проверен
на PostgreSQL 18.

## Проблема двойной записи

Любой порядок двух независимых записей ломается при падении между ними:

| Порядок | Сбой | Результат |
|---|---|---|
| commit в БД, затем publish | процесс упал или брокер недоступен после commit | данные изменены, события нет — потребители не узнают никогда |
| publish, затем commit | commit не прошёл (constraint, deadlock, таймаут) | событие о том, чего не было |
| publish внутри транзакции до commit | то же плюс потребитель читает раньше commit | событие-фантом и гонка: потребитель идёт за данными, которых ещё нет |

Повторы на стороне приложения не спасают: процесс, который должен повторить, как раз и упал.
[2PC](../2pc-3pc/index.md) между БД и брокером требует поддержки с обеих сторон: RabbitMQ XA не поддерживает,
а в Kafka участие producer'а во внешнем двухфазном коммите — отдельная опция
`transaction.two.phase.commit.enable`, выключенная по умолчанию (Kafka 4.4).

Симптом в работающей системе: редкие расхождения между сервисами, которые не воспроизводятся и коррелируют
с деплоями, рестартами подов и сетевыми сбоями брокера.

## Схема

```sql
CREATE TABLE outbox (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    event_id       uuid        NOT NULL DEFAULT uuidv7() UNIQUE,
    aggregate_type text        NOT NULL,
    aggregate_id   text        NOT NULL,
    event_type     text        NOT NULL,
    payload        jsonb       NOT NULL,
    created_at     timestamptz NOT NULL DEFAULT now(),
    published_at   timestamptz
);

CREATE INDEX outbox_unpublished_idx ON outbox (id) WHERE published_at IS NULL;
```

- `id` — порядок публикации. `event_id` — идентификатор события для дедупликации у потребителя; он уезжает в брокер
  как `message_id` и не меняется при повторной публикации. `uuidv7()` есть с PostgreSQL 18, на более старых версиях —
  `gen_random_uuid()` или генерация в приложении.
- `aggregate_type` и `aggregate_id` — куда маршрутизировать и по какому ключу сохранять порядок (routing key
  в RabbitMQ, ключ партиции в Kafka).
- Частичный индекс держит в себе только неопубликованные строки, поэтому остаётся маленьким при любой истории.

Запись события — в той же транзакции, что и изменение:

```sql
BEGIN;

UPDATE orders SET status = 'paid' WHERE id = 42 AND status = 'new';

INSERT INTO outbox (aggregate_type, aggregate_id, event_type, payload)
VALUES ('order', '42', 'order.paid', '{"order_id": 42, "amount": 15000}');

COMMIT;
```

Транзакция откатилась — события нет; закоммитилась — событие гарантированно лежит в таблице. В payload кладут всё,
что нужно потребителю: к моменту публикации строка заказа уже могла измениться ещё раз.

## Публикатор: polling

Отдельный процесс (relay) в цикле забирает пачку, публикует и помечает:

```sql
BEGIN;

SELECT id, event_id, aggregate_id, event_type, payload
FROM outbox
WHERE published_at IS NULL
ORDER BY id
LIMIT 100
FOR UPDATE SKIP LOCKED;

UPDATE outbox SET published_at = now() WHERE id = ANY ('{1,2,3}'::bigint[]);

COMMIT;
```

Между `SELECT` и `UPDATE` relay публикует сообщения и дожидается подтверждения брокера (publisher confirms
в [RabbitMQ](../../../infrastructure/message-queues/rabbitmq/reliability/index.md), `acks=all` в Kafka); помечает он
только подтверждённые. `FOR UPDATE SKIP LOCKED` позволяет нескольким экземплярам relay не блокировать друг друга:
строки, взятые одним, другой пропускает. Документация PostgreSQL описывает `SKIP LOCKED` именно как способ избежать
конкуренции потребителей за таблицу-очередь.

Свойства:

- Задержка доставки равна интервалу опроса (обычно 100 мс – 1 с); пустой опрос по частичному индексу дёшев.
- Нужен только доступ к БД — никакой дополнительной инфраструктуры.
- Транзакция relay открыта на время публикации пачки. При зависшем брокере она держит блокировки и снимок, поэтому
  у публикации должен быть таймаут, а размер пачки — умеренным.

Нельзя заменять условие `published_at IS NULL` курсором «`id` больше последнего опубликованного»: значение identity
выдаётся при `INSERT`, а не при `COMMIT`. Транзакция с `id = 10` может закоммититься позже транзакции с `id = 11`;
relay, уже продвинувший курсор до 11, строку 10 не увидит никогда.

## Публикатор: CDC

Вместо опроса таблицы читается журнал транзакций: [Debezium](../../../databases/change-data-capture/debezium/index.md)
подключается к PostgreSQL через logical replication slot и видит каждую вставку в outbox в порядке коммитов.
Преобразование Outbox Event Router превращает строку в сообщение Kafka. По умолчанию (Debezium 3.7) оно ожидает
колонки `id` (uuid события, уходит в заголовок `id`), `aggregatetype` (подставляется в имя топика:
`outbox.event.<aggregatetype>`), `aggregateid` (ключ сообщения) и `payload`:

```properties
transforms=outbox
transforms.outbox.type=io.debezium.transforms.outbox.EventRouter
transforms.outbox.route.by.field=aggregatetype
transforms.outbox.route.topic.replacement=outbox.event.${routedByValue}
```

Router обрабатывает только `INSERT`: удаления отфильтровывает, на `UPDATE` по умолчанию пишет предупреждение. Поэтому
колонка `published_at` при CDC не нужна, а строки можно удалять сразу.

| | Polling | CDC |
|---|---|---|
| Инфраструктура | только БД и процесс relay | Kafka Connect, Debezium, replication slot |
| Задержка | интервал опроса | близко к реальному времени |
| Порядок | по `id`, с оговорками ниже | порядок коммитов из журнала |
| Нагрузка на БД | запросы опроса и `UPDATE` каждой строки | чтение WAL |
| Риски | длинные транзакции relay, раздувание таблицы | забытый slot копит WAL и заполняет диск |
| Целевой брокер | любой | прежде всего Kafka |

Polling — разумный выбор по умолчанию при сотнях событий в секунду и брокере вроде RabbitMQ. CDC оправдан, когда
Kafka Connect уже эксплуатируется, поток большой или нужен строгий порядок коммитов. Общие сведения о подходах —
в [CDC patterns](../../../databases/change-data-capture/patterns/index.md).

PostgreSQL умеет писать сообщение в WAL и без таблицы: `pg_logical_emit_message(true, 'outbox', '{...}')`
с `transactional = true` делает сообщение частью текущей транзакции. Таблицу чистить не нужно, но читать такие
сообщения может только потребитель logical decoding, который их понимает.

Запись и проверка через SQL-интерфейс слота (плагин `test_decoding` печатает текст; `peek` читает без сдвига
позиции слота, `get` — со сдвигом):

```sql
SELECT pg_create_logical_replication_slot('outbox_peek', 'test_decoding');

BEGIN;
UPDATE orders SET status = 'paid' WHERE id = 42;
SELECT pg_logical_emit_message(true, 'outbox', '{"id":"0193b2c4","type":"order.paid","order_id":42}');
COMMIT;

SELECT lsn, xid, data
FROM pg_logical_slot_peek_changes('outbox_peek', NULL, NULL)
WHERE data LIKE 'message:%';

SELECT pg_drop_replication_slot('outbox_peek');
```

Сообщение приходит строкой вида `message: transactional: 1 prefix: outbox, sz: 51 content:{...}` между `BEGIN` и
`COMMIT` своей транзакции; при откате транзакции его в потоке нет. С `transactional = false` сообщение пишется
сразу и переживает откат — для outbox это не подходит. Слот `outbox_peek` нужен только для проверки: забытый, он
копит WAL, как любой другой (см.
[слоты](../../../databases/relational/postgres/wal-and-replication/index.md#Слоты-и-переполнение-диска)).

Debezium (3.7) читает такие сообщения только через плагин `pgoutput` и на PostgreSQL 14+. Событие имеет
`op: "m"`, ключ — `prefix`, а тело лежит в `message.content` в base64 (кодирование задаёт
`binary.handling.mode`); у транзакционного сообщения в `source` есть `txId` и `lsn`:

```json
{
  "op": "m",
  "ts_ms": 1765612800123,
  "source": {"connector": "postgresql", "db": "shop", "schema": "", "table": "", "txId": 556, "lsn": 46523128},
  "message": {
    "prefix": "outbox",
    "content": "eyJpZCI6IjAxOTNiMmM0IiwidHlwZSI6Im9yZGVyLnBhaWQiLCJvcmRlcl9pZCI6NDJ9"
  }
}
```

На стороне коннектора нужны `plugin.name=pgoutput`, `message.prefix.include.list=outbox` (иначе придут сообщения
всех префиксов, включая чужие расширения) и, если таблицы не отслеживаются вовсе,
`publication.autocreate.mode=no_tables`. Преобразование
`io.debezium.connector.postgresql.transforms.DecodeLogicalDecodingMessageContent` разворачивает JSON из `content`
в поле `after` и меняет `op` на `c` — после него событие выглядит как вставка строки, и к нему применим тот же
Outbox Event Router. Переход с таблицы на сообщения меняет главное в эксплуатации: пропущенное событие нельзя
перечитать запросом к таблице, единственная копия — в WAL до тех пор, пока его удерживает слот.

### Debezium Server и RabbitMQ

Kafka для CDC не обязательна. Debezium Server — отдельное приложение, которое запускает тот же коннектор и
отдаёт события в один из приёмников (sink), в том числе в RabbitMQ: `rabbitmq` публикует по AMQP 0-9-1 в
exchange, `rabbitmqstream` — в stream по собственному протоколу (порт 5552). Конфигурация —
`application.properties`:

```properties
debezium.source.connector.class=io.debezium.connector.postgresql.PostgresConnector
debezium.source.database.hostname=postgres
debezium.source.database.port=5432
debezium.source.database.user=debezium
debezium.source.database.password=${DB_PASSWORD}
debezium.source.database.dbname=shop
debezium.source.topic.prefix=shop
debezium.source.plugin.name=pgoutput
debezium.source.slot.name=debezium_outbox
debezium.source.publication.name=dbz_outbox
debezium.source.publication.autocreate.mode=filtered
debezium.source.table.include.list=public.outbox
debezium.source.heartbeat.interval.ms=10000
debezium.source.offset.storage.file.filename=data/offsets.dat
debezium.source.offset.flush.interval.ms=0

debezium.transforms=outbox
debezium.transforms.outbox.type=io.debezium.transforms.outbox.EventRouter
debezium.transforms.outbox.route.by.field=aggregatetype
debezium.transforms.outbox.route.topic.replacement=events.${routedByValue}

debezium.sink.type=rabbitmq
debezium.sink.rabbitmq.connection.host=rabbitmq
debezium.sink.rabbitmq.connection.port=5672
debezium.sink.rabbitmq.connection.username=debezium
debezium.sink.rabbitmq.connection.password=${RABBITMQ_PASSWORD}
debezium.sink.rabbitmq.connection.virtual.host=/
debezium.sink.rabbitmq.routingKey.source=key
debezium.sink.rabbitmq.deliveryMode=2
debezium.sink.rabbitmq.ackTimeout=30000
```

Как событие попадает в брокер:

- Exchange по умолчанию — имя топика, то есть результат маршрутизации Router: `events.order`, `events.payment`.
  Фиксированный exchange задаёт `debezium.sink.rabbitmq.exchange`. Exchange, очереди и привязки должны
  существовать заранее (definitions брокера): `autoCreateRoutingKey` по умолчанию `false`, а сообщение в
  несуществующий exchange закрывает канал.
- Routing key выбирает `routingKey.source`: `static` (по умолчанию; значение из `routingKey`, пустая строка),
  `topic` (совпадает с именем exchange) или `key` (ключ записи — у Router это `aggregateid`). Маршрутизации по
  типу события из коробки нет: её получают, разводя типы по exchange через `route.topic.replacement`, либо
  кладут в `aggregatetype` то, по чему маршрутизируют.
- `deliveryMode=2` — persistent-сообщения; приёмник ждёт publisher confirm до `ackTimeout` и только после
  подтверждения пачки коннектор сохраняет offset (LSN). Падение между подтверждением и записью offset даёт
  повторную публикацию: гарантия та же at-least-once, потребитель обязан быть идемпотентным.
- Offset хранится вне PostgreSQL: по умолчанию в файле `offset.storage.file.filename`. В Kubernetes это
  persistent volume и один экземпляр (StatefulSet с одной репликой либо Deployment со стратегией `Recreate`):
  два экземпляра на одном слоте работать не могут, слот отдаёт поток одному потребителю.
- Потеря файла offset при живом слоте приводит к повторному снапшоту таблицы и дублям; потеря слота при живом
  offset — к пропуску событий, записанных за время простоя. Оба случая проверяют на стенде до продакшена.

По сравнению с polling relay это ещё один stateful-процесс и слот, за которым нужно следить; взамен исчезают
запросы опроса и `UPDATE` каждой строки, а порядок публикации равен порядку коммитов.

## Порядок и повторы

- Доставка — **at-least-once**. Relay может упасть после публикации, но до `UPDATE`; после рестарта он опубликует те
  же строки ещё раз. Потребитель обязан быть идемпотентным —
  см. [idempotent consumer](../idempotent-consumer/index.md). `event_id` при повторе тот же, это и есть ключ
  дедупликации.
- Порядок событий одного агрегата сохраняется, если бизнес-транзакция сначала блокирует строку агрегата (`UPDATE`
  или `SELECT ... FOR UPDATE`), а потом вставляет в outbox: вторая транзакция по тому же заказу получит свой `id`
  только после коммита первой.
- Порядок между разными агрегатами по `id` не гарантирован (см. выше про identity и commit) — на него не стоит
  опираться.
- Несколько экземпляров relay со `SKIP LOCKED` публикуют пачки параллельно и порядок ломают. Если он важен — один
  активный relay (например, под `pg_advisory_lock`) или деление по хешу `aggregate_id` между экземплярами.
- Ошибка в середине пачки: публикацию останавливают на первом неподтверждённом сообщении и помечают только префикс.
  Пропустить «плохое» событие и пойти дальше — значит переставить события агрегата местами.
- Событие, которое не публикуется никогда (слишком большое, нет exchange), блокирует очередь. Нужен счётчик попыток
  и алерт, а не молчаливый пропуск.

## Очистка таблицы

Опубликованные строки удаляют пачками, чтобы не держать долгих блокировок и не создавать всплеск WAL:

```sql
WITH doomed AS (
    SELECT id FROM outbox
    WHERE published_at < now() - interval '7 days'
    ORDER BY id
    LIMIT 5000
)
DELETE FROM outbox o USING doomed d WHERE o.id = d.id;
```

- Срок хранения — сколько нужно для разбора инцидентов и повторной публикации; для самой гарантии доставки
  опубликованные строки не нужны.
- Outbox — таблица с высокой долей вставок и удалений; autovacuum для неё стоит настроить агрессивнее, иначе
  она и её индексы раздуваются.
- При большом потоке удобнее секционировать по дням и удалять секции целиком
  (`DROP TABLE` секции вместо `DELETE`).

Главная метрика — отставание публикации:

```sql
SELECT count(*) AS backlog, now() - min(created_at) AS oldest_age
FROM outbox
WHERE published_at IS NULL;
```

Алерт ставят на `oldest_age`: растущее значение означает, что relay стоит или брокер не принимает сообщения.

## Типичные ошибки

- Событие пишется в outbox отдельной транзакцией «после» бизнес-изменения — двойная запись осталась, просто переехала.
- Relay помечает строку опубликованной до подтверждения брокера — потеря события при сбое.
- Публикация без publisher confirms: сообщение «отправлено» в сокет, строка помечена, брокер его не принял.
- В payload только идентификатор, потребитель идёт за данными по API и получает уже следующее состояние.
- Нет мониторинга отставания: остановившийся relay обнаруживают через часы по жалобам соседней команды.
- Outbox используют как шину между модулями одного сервиса с транзакционными ожиданиями — доставка асинхронная,
  и читатель должен быть готов к задержке.

Outbox решает сторону отправителя. Принимающая сторона — [idempotent consumer](../idempotent-consumer/index.md),
многошаговые процессы поверх обоих — [saga](../saga-pattern/index.md), общая картина гарантий —
[семантики доставки](../delivery-semantics/index.md). Пример потребителя outbox —
[синхронизация каталога в Elasticsearch](../../../databases/nosql/search/elasticsearch/indexing-and-sync/index.md).

## Источники

- [Pattern: Transactional outbox — microservices.io](https://microservices.io/patterns/data/transactional-outbox.html)
- [Outbox Event Router — Debezium 3.7](https://debezium.io/documentation/reference/stable/transformations/outbox-event-router.html)
- [SELECT, The Locking Clause — PostgreSQL](https://www.postgresql.org/docs/current/sql-select.html)
- [System Administration Functions: pg_logical_emit_message — PostgreSQL](https://www.postgresql.org/docs/current/functions-admin.html)
- [Logical Decoding: SQL Interface — PostgreSQL](https://www.postgresql.org/docs/current/logicaldecoding-example.html)
- [Debezium connector for PostgreSQL: message events — Debezium 3.7](https://debezium.io/documentation/reference/stable/connectors/postgresql.html)
- [Decode logical decoding message content — Debezium 3.7](https://debezium.io/documentation/reference/stable/transformations/decode-logical-decoding-message-content.html)
- [Debezium Server: RabbitMQ sink — Debezium 3.7](https://debezium.io/documentation/reference/stable/operations/debezium-server.html)
- [Producer Configs — Apache Kafka 4.4](https://kafka.apache.org/44/configuration/producer-configs/)
- [Consumer Acknowledgements and Publisher Confirms — RabbitMQ](https://www.rabbitmq.com/docs/confirms)
