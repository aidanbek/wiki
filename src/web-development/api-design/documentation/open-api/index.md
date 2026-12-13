# OpenAPI

OpenAPI — спецификация формата, которым описывают HTTP API: пути, операции, параметры, тела запросов и ответов,
ошибки, схемы авторизации. Документ в YAML или JSON читают и люди, и инструменты: из него собирают страницу
документации, генерируют клиентов, проверяют ответы в тестах и ловят ломающие изменения в CI. Здесь — версии
спецификации, устройство документа на примере двух операций с ошибками в формате Problem Details, переиспользование
через `$ref` и `components`, линтинг Spectral, проверка совместимости oasdiff и задания GitLab CI. Инструменты
визуализации и генерации — на странице [Swagger](../swagger/index.md).

Сверено со спецификацией OpenAPI 3.2.1, документацией Spectral 6.17, релизами oasdiff 1.43, Scramble 0.13 и
swagger-php 7.15 (декабрь 2026). Код на странице не запускался.

## Версии

| Версия | Что важно |
| --- | --- |
| 2.0 | Бывшая Swagger Specification; ещё встречается в старых сервисах и генераторах |
| 3.0.x | `components`, несколько `servers`, `requestBody`, `oneOf`/`anyOf`; схемы — собственное подмножество JSON Schema с `nullable` |
| 3.1.x | Схемы — полноценный JSON Schema 2020-12: `type: [string, "null"]` вместо `nullable`, `examples`, `const`; поле `jsonSchemaDialect`; раздел `webhooks` |
| 3.2.x | Метод QUERY (`query` в Path Item) и произвольные методы (`additionalOperations`); расположение параметра `querystring`; поле `$self`; иерархия тегов; потоковые медиатипы, в том числе SSE. Обратно совместима с 3.1 |

Актуальная версия — 3.2.1 (опубликована 10 сентября 2026), первая 3.2.0 вышла в сентябре 2025. Выбирать версию
документа стоит по самому слабому инструменту в цепочке, а не по свежести спецификации:

- Scramble по умолчанию генерирует 3.1.0, 3.2 — по явному включению; swagger-php 7 умеет 3.0, 3.1 и 3.2.
- Spectral поддерживает 3.2 с 6.17.0, Swagger UI показывает поля 3.2 (`additionalOperations`) с 5.34.
- Генераторы клиентов отстают: OpenAPI Generator ещё чинит схемы 3.1, Swagger Codegen 3.x заявляет только 3.0.

Для сервиса на Laravel разумная точка в конце 2026 года — 3.1: её понимают все звенья. На 3.2 переходят, когда
нужен метод QUERY или описание потоков и все инструменты в конвейере его поддерживают.

## Устройство документа

| Раздел | Что в нём |
| --- | --- |
| `openapi` | Версия спецификации, по которой написан документ |
| `info` | Название, версия документа (`info.version`), описание, контакты |
| `servers` | Базовые адреса: продакшен, стейджинг |
| `paths` | Путь → Path Item → операции по методам (`get`, `post`, ...) |
| `components` | Переиспользуемые схемы, ответы, параметры, заголовки, примеры, схемы безопасности |
| `security` | Авторизация по умолчанию для всех операций |
| `tags` | Группировка операций на странице документации |
| `webhooks` | Запросы, которые сервис сам отправляет клиентам (с 3.1) |

У операции важнее всего `operationId`: из него генератор делает имя метода клиента, а линтер и oasdiff по нему
сопоставляют операции. Его выбирают раз и не меняют.

## Пример: заказ и его ошибки

Две операции — создание заказа и чтение по идентификатору. Ошибки описаны в формате
[Problem Details](../../problem-details/index.md) с типом содержимого `application/problem+json`; ошибки валидации —
с расширением `errors`, как на странице [Ошибки и валидация](../../errors/index.md).

```yaml
openapi: 3.1.0
info:
  title: Marketplace Orders API
  version: 1.4.0
servers:
  - url: https://api.example.kz/api/v1
security:
  - bearerAuth: []
tags:
  - name: orders
    description: Заказы покупателя
paths:
  /orders:
    post:
      operationId: createOrder
      tags: [orders]
      summary: Создать заказ
      parameters:
        - $ref: '#/components/parameters/IdempotencyKey'
      requestBody:
        required: true
        content:
          application/json:
            schema: {$ref: '#/components/schemas/CreateOrderRequest'}
      responses:
        '201':
          description: Заказ создан
          headers:
            Location:
              schema: {type: string, format: uri}
          content:
            application/json:
              schema: {$ref: '#/components/schemas/Order'}
        '401': {$ref: '#/components/responses/Unauthenticated'}
        '409': {$ref: '#/components/responses/Conflict'}
        '422': {$ref: '#/components/responses/ValidationFailed'}
  /orders/{orderId}:
    get:
      operationId: getOrder
      tags: [orders]
      summary: Получить заказ
      parameters:
        - $ref: '#/components/parameters/OrderId'
      responses:
        '200':
          description: Заказ
          content:
            application/json:
              schema: {$ref: '#/components/schemas/Order'}
        '401': {$ref: '#/components/responses/Unauthenticated'}
        '404': {$ref: '#/components/responses/NotFound'}
components:
  securitySchemes:
    bearerAuth: {type: http, scheme: bearer}
  parameters:
    OrderId:
      name: orderId
      in: path
      required: true
      schema: {type: string, format: uuid}
    IdempotencyKey:
      name: Idempotency-Key
      in: header
      required: true
      schema: {type: string, format: uuid}
  schemas:
    CreateOrderRequest:
      type: object
      required: [items]
      properties:
        items:
          type: array
          minItems: 1
          items:
            type: object
            required: [offer_id, quantity]
            properties:
              offer_id: {type: integer}
              quantity: {type: integer, minimum: 1}
    Order:
      type: object
      required: [id, status, total, created_at]
      properties:
        id: {type: string, format: uuid}
        status: {type: string, enum: [new, paid, shipped, cancelled]}
        total: {$ref: '#/components/schemas/Money'}
        created_at: {type: string, format: date-time}
        cancelled_at: {type: [string, 'null'], format: date-time}
    Money:
      type: object
      required: [amount, currency]
      properties:
        amount: {type: string, pattern: '^\d+\.\d{2}$', examples: ['15400.00']}
        currency: {type: string, const: KZT}
    Problem:
      type: object
      required: [type, title, status]
      properties:
        type: {type: string, format: uri-reference}
        title: {type: string}
        status: {type: integer}
        detail: {type: string}
        instance: {type: string}
        request_id: {type: string}
    ValidationProblem:
      allOf:
        - $ref: '#/components/schemas/Problem'
        - type: object
          required: [errors]
          properties:
            errors:
              type: array
              items:
                type: object
                required: [pointer, code, detail]
                properties:
                  pointer: {type: string}
                  code: {type: string}
                  detail: {type: string}
  responses:
    Unauthenticated:
      description: Нет токена или он просрочен
      content:
        application/problem+json:
          schema: {$ref: '#/components/schemas/Problem'}
    NotFound:
      description: Заказ не найден или принадлежит другому покупателю
      content:
        application/problem+json:
          schema: {$ref: '#/components/schemas/Problem'}
    Conflict:
      description: Действие противоречит состоянию (нет остатка, ключ идемпотентности занят)
      content:
        application/problem+json:
          schema: {$ref: '#/components/schemas/Problem'}
          examples:
            outOfStock:
              value:
                type: https://api.example.kz/problems/offer-out-of-stock
                title: Товара нет в наличии
                status: 409
                request_id: 01JEZ3M8K2T9Q4W7XN5C6R1VBD
    ValidationFailed:
      description: Поля запроса не прошли проверку
      content:
        application/problem+json:
          schema: {$ref: '#/components/schemas/ValidationProblem'}
          examples:
            emptyItems:
              value:
                type: https://api.example.kz/problems/validation-failed
                title: Запрос не прошёл проверку
                status: 422
                errors:
                  - {pointer: /items, code: min, detail: Добавьте хотя бы один товар.}
```

Что в примере сделано намеренно:

- Каждая операция перечисляет все ответы, которые клиент должен обработать, а не только 2xx.
- Ошибки — общие ответы из `components.responses`: формат один на весь API, и поменять его можно в одном месте.
- Сумма — строка с двумя знаками после точки: число с плавающей точкой в JSON теряет копейки у клиентов на JS.
- `cancelled_at` может быть `null` — в 3.1 это тип-массив, `nullable` из 3.0 здесь не работает.
- У ошибок есть `examples`: Swagger UI и мок-серверы показывают и отдают их как есть.

## `$ref` и `components`

`$ref` — ссылка JSON Reference: на объект внутри документа (`#/components/schemas/Order`) или в другом файле
(`./schemas/order.yaml`, `./common.yaml#/components/responses/NotFound`).

- В `components` выносят всё, что встречается дважды: схемы, ответы ошибок, параметры пагинации и
  `Idempotency-Key`, заголовки `RateLimit` и `Retry-After`.
- Большую спецификацию раскладывают по файлам (`paths/`, `schemas/`, `responses/`), а перед публикацией собирают
  в один файл командой bundle: не все инструменты разрешают внешние ссылки одинаково.
- В схемах 3.1 (JSON Schema 2020-12) `$ref` может стоять рядом с другими ключевыми словами. У остальных объектов
  (ответы, параметры) рядом с `$ref` допустимы только `summary` и `description`; другие соседние поля не определены.
- Общие для нескольких сервисов компоненты (Problem, Money, пагинация) держат в отдельном файле и подключают
  внешней ссылкой с зафиксированной версией, а не копируют.

## Линтинг: Spectral

Spectral проверяет документ на соответствие спецификации и правилам стиля. Встроенный набор `spectral:oas` ловит
отсутствующие `operationId`, неиспользуемые компоненты, неверные примеры; собственные правила закрепляют
договорённости команды.

```yaml
extends:
  - spectral:oas
rules:
  paths-kebab-case:
    description: Пути в kebab-case
    message: '{{property}} должен быть в kebab-case'
    severity: error
    given: $.paths[*]~
    then:
      function: pattern
      functionOptions:
        match: '^(\/|[a-z0-9-.]+|{[a-zA-Z0-9_]+})+$'
  errors-are-problem-details:
    description: Ответы 4xx и 5xx отдаются в формате application/problem+json
    severity: error
    given: $.paths[*][*].responses[?(@property.match(/^[45]/))].content
    then:
      function: schema
      functionOptions:
        schema:
          type: object
          required: ['application/problem+json']
  operation-has-error-responses:
    description: У операции описан хотя бы один ответ с ошибкой
    severity: warn
    given: $.paths[*][get,post,put,patch,delete].responses
    then:
      function: schema
      functionOptions:
        schema:
          type: object
          not:
            propertyNames:
              not:
                pattern: '^[45]'
```

- Файл `.spectral.yaml` в корне репозитория Spectral находит сам; иначе путь передают через `--ruleset`.
- Третье правило читается как «не все коды ответа вне 4xx и 5xx»: в JSON Schema нет прямого «есть хотя бы один
  ключ по шаблону», поэтому условие записано через двойное отрицание.
- Правила работают на документе с разрешёнными `$ref`, поэтому ответ, вынесенный в `components`, проверяется так
  же, как описанный на месте.
- Порог падения задаёт `--fail-severity` (`error`, `warn`, `info`, `hint`, по умолчанию `error`).

## Обратная совместимость: oasdiff

oasdiff сравнивает две версии спецификации и делит изменения на `ERR` (ломающее), `WARN` (нельзя подтвердить по
документу) и `INFO`. Удаление поля ответа, новый обязательный параметр, сужение `enum` в запросе, смена типа —
`ERR`. Подробный разбор ломающих изменений, правила вывода из эксплуатации и готовая пара заданий GitLab CI —
на странице [Versioning](../../versioning/index.md#проверка-совместимости-в-ci).

```bash
oasdiff breaking openapi.base.yaml docs/openapi.yaml --fail-on ERR
oasdiff changelog openapi.base.yaml docs/openapi.yaml --format markdown
```

`changelog` прикладывают к описанию merge request и заметкам для фронтенда. Поддержка 3.1 в README oasdiff долго
шла с пометкой beta; для документов 3.2 её проверяют на своей спецификации, прежде чем делать задание обязательным.

## Проверка в GitLab CI

На каждый merge request: спецификация актуальна (code-first), проходит линтер, не ломает клиентов (oasdiff).

```yaml
openapi:export:
  stage: lint
  image: $PHP_IMAGE
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
  script:
    - composer install --no-interaction --prefer-dist
    - php artisan scramble:export --path=docs/openapi.json
    - git diff --exit-code -- docs/openapi.json

openapi:lint:
  stage: lint
  image: node:22-alpine
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
      changes:
        - docs/openapi.*
        - .spectral.yaml
  script:
    - npx --yes @stoplight/spectral-cli@6.17.1 lint docs/openapi.json --format junit > spectral.xml
  artifacts:
    when: always
    reports:
      junit: spectral.xml
```

- `$PHP_IMAGE` — образ приложения с PHP и Composer, тот же, что в остальных заданиях конвейера.
- `openapi:export` падает, если разработчик поменял контроллер или ресурс, но не перегенерировал и не закоммитил
  файл. Так diff контракта всегда виден на ревью. При spec-first вместо него работает проверка ответов по схеме в
  feature-тестах ([contract testing](../../../../testing/contract-testing/index.md#provider-driven-контракт--openapi)).
- Отчёт Spectral в формате `junit` виден во вкладке тестов merge request (есть и формат `gitlab`). Версии
  Spectral и oasdiff закрепляют: обновление набора правил не должно внезапно ронять все конвейеры.

## Инструменты для Laravel

| Инструмент | Подход | Что делает |
| --- | --- | --- |
| Scramble (`dedoc/scramble`) | Code-first без аннотаций | Выводит схемы из маршрутов, FormRequest, `JsonResource`, исключений; UI на Stoplight Elements; `scramble:export` |
| swagger-php (`zircote/swagger-php`) | Code-first с атрибутами | PHP-атрибуты `#[OA\...]` в коде, генерация `./vendor/bin/openapi app -o openapi.yaml` |
| L5-Swagger (`darkaonline/l5-swagger`) | Обёртка над swagger-php | Генерация через swagger-php и Swagger UI внутри Laravel |
| Spectator (`hotmeteor/spectator`) | Проверка по готовой спецификации | Feature-тест сверяет запрос и ответ с `openapi.yaml` |

Выбор между ними — на странице [Documentation](../index.md#что-выбрать-для-laravel-сервиса). Схему ошибок в
сгенерированном файле сверяют с тем, что реально отдаёт обработчик исключений, — правилом `errors-are-problem-details`.

## Типичные ошибки

- Спецификация описывает только успешные ответы.
- Разные схемы ошибок в разных операциях: часть — `{"message": ...}`, часть — Problem Details.
- `operationId` меняется при рефакторинге — сгенерированные клиенты получают новые имена методов.
- Линтер и oasdiff запускаются, но с `allow_failure: true`: замечания копятся, никто их не читает.

## См. также

- [Documentation](../index.md) — code-first против spec-first, выбор инструмента.
- [Swagger](../swagger/index.md) — UI, Editor, генерация клиентов.
- [AsyncAPI](../../async-api/index.md) — описание событий шины.
- [Problem Details](../../problem-details/index.md), [Ошибки и валидация](../../errors/index.md)
- [Versioning](../../versioning/index.md), [Idempotency keys](../../idempotency/index.md)
- [Contract testing](../../../../testing/contract-testing/index.md)
- [GitLab CI: конвейер Laravel](../../../../tools-and-setup/ci-cd/gitlab-ci/laravel-pipeline/index.md)

## Источники

- [OpenAPI Specification v3.2.1](https://spec.openapis.org/oas/v3.2.1.html),
  [список версий](https://spec.openapis.org/oas/)
- [Spectral: CLI](https://github.com/stoplightio/spectral/blob/develop/docs/guides/2-cli.md),
  [Rulesets](https://github.com/stoplightio/spectral/blob/develop/docs/getting-started/3-rulesets.md),
  [releases](https://github.com/stoplightio/spectral/releases)
- [oasdiff](https://github.com/oasdiff/oasdiff), [releases](https://github.com/oasdiff/oasdiff/releases)
- [Scramble](https://scramble.dedoc.co/), [Exporting specification](https://scramble.dedoc.co/usage/export),
  [releases](https://github.com/dedoc/scramble/releases)
- [swagger-php: Generating OpenAPI documents](https://zircote.com/swagger-php/guide/generating-openapi-documents.html)
- [L5-Swagger](https://github.com/DarkaOnLine/L5-Swagger)
- [Spectator](https://github.com/hotmeteor/spectator)
- [RFC 9457: Problem Details for HTTP APIs](https://www.rfc-editor.org/rfc/rfc9457)
