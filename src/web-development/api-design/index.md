# API Design

Проектирование API — это решения, которые клиент видит в контракте и которые дорого менять после первого
релиза: как описан контракт, как он развивается, как выглядят ошибки, как отдаются большие наборы, что будет при
повторе запроса и при превышении лимита. Раздел собирает эти сквозные вопросы для HTTP API и событийных контрактов.
Семантика самого протокола — в [HTTP](../http/index.md), моделирование ресурсов — в [REST](../rest/index.md).

Сверено с RFC 9457 и draft-ietf-httpapi-idempotency-key-header-09 (декабрь 2026). Кода на странице нет.

## Разделы

Контракт и его развитие:

- [Documentation](documentation/index.md) — машиночитаемое описание контракта:
  [OpenAPI](documentation/open-api/index.md) как формат, [Swagger](documentation/swagger/index.md) как
  инструменты.
- [AsyncAPI](async-api/index.md) — контракт событий в шине (RabbitMQ): каналы, сообщения, схемы payload.
- [Versioning](versioning/index.md) — что считать ломающим изменением, `Deprecation` и `Sunset`, проверка
  совместимости в CI. Способы указать версию: [в URL](versioning/url-versioning/index.md),
  [в заголовке](versioning/header-versioning/index.md),
  [через тип содержимого](versioning/content-negotiation/index.md).

Ответы и ошибки:

- [Ошибки и валидация](errors/index.md) — доменные ошибки и коды HTTP, формат ошибок валидации, коды ошибок,
  `request_id`, обработчик исключений Laravel.
- [Problem Details](problem-details/index.md) — формат тела ошибки по RFC 9457: поля, расширения, `about:blank`,
  разбор на клиенте.

Большие наборы данных:

- [Pagination](pagination/index.md) — выбор подхода, keyset в PostgreSQL, цена `COUNT(*)`, формат ответа.
  Подробности: [offset и page](pagination/offset-based/index.md), [курсоры](pagination/cursor-based/index.md).

Повторы и нагрузка:

- [Idempotency Keys](idempotency/index.md) — безопасный повтор POST и PATCH: область ключа, таблица и гонки,
  внешний побочный эффект.
- [Rate Limiting](rate-limiting/index.md) — лимиты как часть контракта: `429`, заголовки, ключ подсчёта, квоты.

Гипермедиа:

- [HATEOAS](hateoas/index.md) — ссылки на допустимые действия в ответе.

## Какую страницу открыть

| Вопрос | Страница |
| --- | --- |
| Какой код вернуть, если заказ уже отменён | [Ошибки и валидация](errors/index.md) |
| Как устроено тело ошибки и что клиенту в нём искать | [Problem Details](problem-details/index.md) |
| Клиент повторил оплату после таймаута — как не списать дважды | [Idempotency Keys](idempotency/index.md) |
| Переименовать поле в ответе — это ломающее изменение? | [Versioning](versioning/index.md) |
| Список товаров тормозит на дальних страницах | [Pagination](pagination/index.md) |
| Партнёр шлёт слишком много запросов | [Rate Limiting](rate-limiting/index.md) |
| Где описать контракт и как проверять его в CI | [OpenAPI](documentation/open-api/index.md) |
| Как описать события, которыми обмениваются сервисы | [AsyncAPI](async-api/index.md) |
| Какой алгоритм защитит сервис от перегрузки | [Resilience](../../infrastructure/resilience/rate-limiting/index.md) |

## Решения для нового эндпоинта

Список вопросов, на которые стоит ответить до того, как эндпоинт попадёт в спецификацию:

| Решение | Варианты | Где подробно |
| --- | --- | --- |
| Метод и ресурс | `POST` на коллекцию или `PUT` с клиентским id | [Ресурсы](../rest/resource-design/index.md) |
| Повтор запроса | Идемпотентен по методу или нужен `Idempotency-Key` | [Idempotency Keys](idempotency/index.md) |
| Ошибки | Перечень типов проблем и кодов HTTP для операции | [Ошибки и валидация](errors/index.md) |
| Список | Offset, keyset, курсор; нужен ли `total` | [Pagination](pagination/index.md) |
| Долгая операция | Сразу результат или `202` со ссылкой на статус | [Коды](../http/methods-and-status-codes/index.md) |
| Лимиты | Ключ подсчёта и квота; что увидит клиент при `429` | [Rate Limiting](rate-limiting/index.md) |
| Совместимость | Только новые поля; ломающее изменение — новая версия | [Versioning](versioning/index.md) |
| Контракт | Описание в OpenAPI до или вместе с кодом, линтинг и diff в CI | [Documentation](documentation/index.md) |

## Принципы

- Контракт раньше реализации: спецификация обсуждается и ревьюится как код, реализация проверяется по ней.
- Совместимость по умолчанию: поля добавляют, а не меняют; клиенты игнорируют незнакомые поля и значения;
  ломающее изменение — через новую версию с объявленным сроком отключения.
- Единообразие важнее локального удобства: одинаковые формат ошибок, пагинация, имена полей и форматы дат во всех
  эндпоинтах и сервисах одного API.
- Ошибка — часть контракта: у каждой операции перечислены возможные типы проблем, клиент ветвится по `type`, а не
  по тексту.
- Повтор — норма, а не исключение: сеть рвётся, клиенты и прокси ретраят, поэтому опасные операции защищены
  ключами идемпотентности, а лимиты сообщают, когда повторять.

## Соседние разделы

- [REST](../rest/index.md), [HTTP](../http/index.md) — модель ресурсов и семантика протокола.
- [API Gateway](../api-gateway/index.md) — аутентификация, лимиты и маршрутизация на входе.
- [GraphQL](../graphql/index.md), [gRPC](../grpc/index.md) — другие стили API со своими ответами на те же вопросы.
- [Webhooks](../webhooks/index.md), [Realtime](../realtime/index.md) — когда сервер сам сообщает клиенту о событиях.

## См. также

- [Contract testing](../../testing/contract-testing/index.md) — проверка, что провайдер и потребитель понимают
  контракт одинаково.
- [Transactional Outbox](../../distributed-systems/distributed-transactions/outbox/index.md),
  [Idempotent Consumer](../../distributed-systems/distributed-transactions/idempotent-consumer/index.md) —
  надёжная публикация и обработка событий.
- [Retry Patterns](../../infrastructure/resilience/retry-patterns/index.md),
  [Timeout Strategies](../../infrastructure/resilience/timeout-strategies/index.md)

## Источники

- [RFC 9110: HTTP Semantics](https://www.rfc-editor.org/rfc/rfc9110)
- [RFC 9457: Problem Details for HTTP APIs](https://www.rfc-editor.org/rfc/rfc9457)
- [draft-ietf-httpapi-idempotency-key-header-09](https://datatracker.ietf.org/doc/draft-ietf-httpapi-idempotency-key-header/09/)
