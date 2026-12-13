# AsyncAPI

AsyncAPI — спецификация для описания событийных API: какие сообщения сервис отправляет и принимает, по каким
каналам, в каком формате и с какими настройками брокера. Для обмена через RabbitMQ это то же, что
[OpenAPI](../documentation/open-api/index.md) для HTTP: один документ, из которого собирают страницу документации,
проверяют совместимость изменений и строят контрактные тесты. Здесь — модель документа версии 3, пример для
издателя и потребителя события через topic exchange, привязки (bindings) AMQP, генерация документации и проверка в
GitLab CI.

Сверено со спецификацией AsyncAPI 3.1.0, описанием AMQP bindings 0.3.0, документацией AsyncAPI CLI 5.0.7,
html-template 3.5.0 и релизами Spectral 6.17 (декабрь 2026). Код на странице не запускался.

## Версии

| Версия | Что важно |
| --- | --- |
| 2.x | Операции `publish`/`subscribe` внутри канала, причём смысл описан с точки зрения клиента, а не самого сервиса — частая путаница |
| 3.0.0 (декабрь 2023) | Каналы и операции разделены; операция — `action: send` или `receive` с точки зрения описываемого приложения; адрес канала отделён от его идентификатора; `messageId` удалён |
| 3.1.0 (январь 2026) | Добавлены привязки ROS 2; модель документа не менялась |

Документы 2.x и 3.x несовместимы по структуре; для новых описаний берут 3.x. Spectral поддерживает AsyncAPI 3 с
версии 6.14 и 3.1.0 — с 6.17.

## Модель документа

| Раздел | Что в нём | Аналог в RabbitMQ |
| --- | --- | --- |
| `info` | Название, версия документа, описание | — |
| `servers` | Брокеры: `host`, `protocol` (`amqp`), `protocolVersion` | Кластер, vhost задаётся в привязке канала |
| `channels` | Адресуемые места, куда попадают сообщения: `address` и список `messages` | Routing key в exchange или очередь |
| `operations` | Что делает приложение: `action` (`send`/`receive`), ссылка на канал, список сообщений | Публикация или потребление |
| `components` | Переиспользуемые сообщения, схемы, привязки, трейты | — |
| `bindings` | Настройки конкретного протокола у сервера, канала, операции, сообщения | Тип exchange, durable, delivery mode, ack |

Главное отличие от OpenAPI: документ описывает одно приложение. Издатель и потребитель одного события пишут каждый
свой документ — у издателя операция `send`, у потребителя `receive`, — а сообщение и его схема общие.

## Привязки AMQP

Привязки AMQP задают, как канал отображается на объекты RabbitMQ. Текущая версия описания — `0.3.0`; если
`bindingVersion` не указан, подразумевается последняя.

| Уровень | Поля | Смысл |
| --- | --- | --- |
| Канал, `is: routingKey` | `exchange`: `name`, `type`, `durable`, `autoDelete`, `vhost` | Адрес канала — routing key, сообщения публикуются в указанный exchange |
| Канал, `is: queue` | `queue`: `name`, `durable`, `exclusive`, `autoDelete`, `vhost` | Адрес канала — очередь, из которой читает потребитель |
| Операция | `expiration`, `userId`, `cc`, `priority`, `deliveryMode`, `mandatory`, `bcc`, `timestamp`, `ack` | Свойства публикации и подтверждения |
| Сообщение | `contentEncoding`, `messageType` | Свойства AMQP-сообщения `content-encoding` и `type` |

Привязка не описывает связку очереди с exchange (binding в терминах RabbitMQ) напрямую: у издателя канал — routing
key в exchange, у потребителя — очередь. Какой ключ привязан к какой очереди, видно из двух документов вместе или
из описания топологии — см.
[Exchanges и маршрутизация](../../../infrastructure/message-queues/rabbitmq/exchanges-and-routing/index.md).

## Пример: событие «заказ оплачен»

Сервис заказов публикует `order.paid` в topic exchange `orders`. Документ издателя:

```yaml
asyncapi: 3.1.0
info:
  title: Orders service events
  version: 2.3.0
  description: События жизненного цикла заказа
defaultContentType: application/json
servers:
  production:
    host: rabbitmq.internal:5672
    protocol: amqp
    protocolVersion: 0.9.1
channels:
  orderPaid:
    address: order.paid
    messages:
      orderPaid:
        $ref: '#/components/messages/OrderPaid'
    bindings:
      amqp:
        is: routingKey
        exchange:
          name: orders
          type: topic
          durable: true
          autoDelete: false
          vhost: /
        bindingVersion: 0.3.0
operations:
  publishOrderPaid:
    action: send
    summary: Публикуется после подтверждения оплаты провайдером
    channel:
      $ref: '#/channels/orderPaid'
    messages:
      - $ref: '#/channels/orderPaid/messages/orderPaid'
    bindings:
      amqp:
        deliveryMode: 2
        timestamp: true
        bindingVersion: 0.3.0
components:
  messages:
    OrderPaid:
      name: OrderPaid
      title: Заказ оплачен
      contentType: application/json
      headers:
        type: object
        required: [message_id, event_version]
        properties:
          message_id:
            type: string
            format: uuid
          correlation_id:
            type: string
          event_version:
            type: integer
            const: 1
      correlationId:
        location: $message.header#/correlation_id
      payload:
        $ref: '#/components/schemas/OrderPaidPayload'
      bindings:
        amqp:
          messageType: order.paid
          bindingVersion: 0.3.0
      examples:
        - name: paidByCard
          headers:
            message_id: 7f0c2a54-3c8e-4f6e-9a39-2a1f6f0f6b11
            correlation_id: 01JEZ3M8K2T9Q4W7XN5C6R1VBD
            event_version: 1
          payload:
            order_id: 5b8f3c1e-8f1d-4b7a-9d42-0c6f2e7a1d90
            paid_at: '2026-12-01T10:15:00+05:00'
            amount:
              amount: '15400.00'
              currency: KZT
            payment_method: card
  schemas:
    OrderPaidPayload:
      type: object
      required: [order_id, paid_at, amount]
      properties:
        order_id:
          type: string
          format: uuid
        paid_at:
          type: string
          format: date-time
        amount:
          type: object
          required: [amount, currency]
          properties:
            amount:
              type: string
              pattern: '^\d+\.\d{2}$'
            currency:
              type: string
        payment_method:
          type: string
          enum: [card, bnpl, wallet]
```

Документ потребителя — сервиса учёта — описывает очередь и операцию `receive`, а сообщение берёт из того же
источника, что и издатель:

```yaml
asyncapi: 3.1.0
info:
  title: Accounting service consumers
  version: 1.0.0
servers:
  production:
    host: rabbitmq.internal:5672
    protocol: amqp
    protocolVersion: 0.9.1
channels:
  orderPaidQueue:
    address: accounting.order-paid
    messages:
      orderPaid:
        $ref: './contracts/orders.asyncapi.yaml#/components/messages/OrderPaid'
    bindings:
      amqp:
        is: queue
        queue:
          name: accounting.order-paid
          durable: true
          exclusive: false
          autoDelete: false
          vhost: /
        bindingVersion: 0.3.0
operations:
  handleOrderPaid:
    action: receive
    channel:
      $ref: '#/channels/orderPaidQueue'
    bindings:
      amqp:
        ack: true
        bindingVersion: 0.3.0
```

Что в примере сделано намеренно:

- Идентификатор сообщения и версия события — в заголовках, а не в теле: по ним потребитель делает
  [идемпотентную обработку](../../../distributed-systems/distributed-transactions/idempotent-consumer/index.md) и
  выбирает обработчик, не разбирая payload.
- `correlationId` указывает, где искать корреляционный идентификатор, — тот же, что в HTTP-запросе, породившем
  событие. По нему связывают логи и трассировку.
- `messageType` совпадает с routing key: потребитель на общей очереди различает события по свойству `type`.
- Схема payload не запрещает дополнительные поля: потребитель должен переживать новое поле, которое издатель
  добавил раньше, чем потребитель обновился.
- Сумма — строка, как и в HTTP API: формат денег один во всех контрактах.

## Схемы сообщений и общий источник

Сообщение — общая часть двух документов, поэтому его хранят в одном месте:

- Отдельный репозиторий или пакет контрактов: `orders.asyncapi.yaml` с `components.messages` и схемами, у каждого
  события своя версия (`order.paid.v1`).
- Документы сервисов ссылаются на него через `$ref` с зафиксированной версией пакета, а не копируют схему.
- Схема payload может быть JSON Schema в отдельном файле; тот же файл использует тест издателя для проверки
  реального сообщения — см. [Contract testing](../../../testing/contract-testing/index.md#схемы-событий-и-реестр).

Правила эволюции события те же, что для HTTP, но жёстче: старое сообщение может лежать в очереди или в dead letter
очереди дольше, чем живёт версия издателя. Добавить необязательное поле — безопасно; удалить поле, сменить тип,
сделать поле обязательным, переименовать routing key — ломающее изменение, которое проводят через новую версию
события и период двойной публикации. Подробно — в разделе о контрактах сообщений шины на странице
[Contract testing](../../../testing/contract-testing/index.md#контракты-сообщений-шины).

## Документация из спецификации

AsyncAPI CLI (`@asyncapi/cli`) собирает статическую HTML-страницу по шаблону:

```bash
npx --yes @asyncapi/cli@5.0.7 generate fromTemplate docs/asyncapi.yaml @asyncapi/html-template@3.5.0 \
  --param singleFile=true --output public/asyncapi --force-write
```

- `singleFile=true` встраивает стили и скрипты в один `index.html` — его удобно публиковать как артефакт CI или
  через GitLab Pages.
- `asyncapi start preview docs/asyncapi.yaml` открывает документ в Studio только для чтения, с разрешёнными
  `$ref`; `asyncapi start studio` — в редакторе. Studio при первом запуске скачивается отдельно (около 450 МБ).
- Генератор умеет строить и модели сообщений для разных языков (библиотека Modelina), но для Laravel-сервиса
  проще держать DTO руками и проверять их тестом по схеме.

## Проверка в GitLab CI

```yaml
asyncapi:lint:
  stage: lint
  image: node:22-alpine
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
      changes:
        - docs/asyncapi.yaml
        - contracts/**/*
  script:
    - npx --yes @stoplight/spectral-cli@6.17.1 lint docs/asyncapi.yaml --format junit > spectral.xml
  artifacts:
    when: always
    reports:
      junit: spectral.xml

asyncapi:diff:
  stage: lint
  image: node:22-alpine
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
      changes:
        - docs/asyncapi.yaml
  allow_failure: true
  script:
    - apk add --no-cache git
    - git fetch origin "$CI_MERGE_REQUEST_TARGET_BRANCH_NAME"
    - git show FETCH_HEAD:docs/asyncapi.yaml > asyncapi.base.yaml
    - npx --yes @asyncapi/cli@5.0.7 diff asyncapi.base.yaml docs/asyncapi.yaml --type breaking

asyncapi:docs:
  stage: build
  image: node:22-alpine
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - npx --yes @asyncapi/cli@5.0.7 generate fromTemplate docs/asyncapi.yaml @asyncapi/html-template@3.5.0
      --param singleFile=true --output public/asyncapi --force-write
  artifacts:
    paths:
      - public/asyncapi
```

- `.spectral.yaml` с `extends: [spectral:asyncapi]` включает встроенные правила для AsyncAPI; собственные правила
  пишутся так же, как для OpenAPI, — например, обязательные `message_id` в заголовках каждого сообщения.
- `asyncapi diff` с `--type breaking` показывает только ломающие изменения. Падает ли команда при их наличии,
  документация CLI не говорит, поэтому задание оставлено информационным, пока это не проверено на своей
  спецификации.
- Линтер и diff проверяют документ, но не код. Соответствие сообщений документу проверяют тесты издателя и
  потребителя по общей схеме.

## Связь с контрактным тестированием

AsyncAPI-документ — provider-driven контракт: издатель заявляет, что отправляет. Сам по себе он не гарантирует
ни того, что код издателя формирует такие сообщения, ни того, что потребитель их обрабатывает.

| Проверка | Что ловит | Где |
| --- | --- | --- |
| Spectral по документу | Ошибки описания, нарушения правил команды | CI репозитория контрактов и сервиса |
| `asyncapi diff` между версиями | Ломающие изменения формата | CI при изменении документа |
| Тест издателя: сообщение против схемы | Код издателя разошёлся с документом | Feature-тест издателя |
| Тест потребителя: обработчик на примерах из схемы | Потребитель не понимает документированное сообщение | Тест потребителя |
| Message pact | Издатель перестал отдавать поле, которое использует конкретный потребитель | Pact Broker |

Для своих сервисов с известными потребителями обычно хватает первых четырёх строк; message pact нужен, когда важно
знать, какие поля кто реально читает. Схемы событий, тесты издателя и потребителя и message pact разобраны на
странице [Contract testing](../../../testing/contract-testing/index.md).

## Типичные ошибки

- Один документ на «всю шину» с операциями всех сервисов: неясно, кто владелец события и кто его меняет.
- Схема сообщения скопирована в документы издателя и потребителя и разошлась.
- Описан payload, но не заголовки и свойства AMQP, по которым потребитель на деле маршрутизирует и
  дедуплицирует.
- В схеме `additionalProperties: false`: новое необязательное поле издателя ломает потребителя на валидации.
- Документ живёт отдельно от кода и не проверяется тестами — через полгода описывает не ту шину.
- Используется AsyncAPI 2.x с `publish`/`subscribe`, и команда спорит, с чьей стороны написана операция.

## См. также

- [OpenAPI](../documentation/open-api/index.md), [Documentation](../documentation/index.md)
- [Contract testing](../../../testing/contract-testing/index.md)
- [RabbitMQ](../../../infrastructure/message-queues/rabbitmq/index.md),
  [Exchanges и маршрутизация](../../../infrastructure/message-queues/rabbitmq/exchanges-and-routing/index.md)
- [Event-driven architecture](../../../fundamentals/app-architecture/event-driven/index.md),
  [Domain events](../../../fundamentals/app-architecture/ddd/domain-events/index.md)
- [Transactional outbox](../../../distributed-systems/distributed-transactions/outbox/index.md),
  [Idempotent consumer](../../../distributed-systems/distributed-transactions/idempotent-consumer/index.md)

## Источники

- [AsyncAPI Specification 3.1.0](https://www.asyncapi.com/docs/reference/specification/latest)
- [AsyncAPI spec: releases](https://github.com/asyncapi/spec/releases)
- [AsyncAPI AMQP Bindings](https://github.com/asyncapi/bindings/blob/master/amqp/README.md)
- [AsyncAPI CLI](https://www.asyncapi.com/docs/tools/cli), [CLI usage](https://www.asyncapi.com/docs/tools/cli/usage)
- [AsyncAPI html-template](https://github.com/asyncapi/html-template)
- [Spectral: releases](https://github.com/stoplightio/spectral/releases)
