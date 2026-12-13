# Webhooks

Вебхук — HTTP-запрос, которым одна система сообщает другой о событии: отправитель делает `POST` на URL, который
получатель зарегистрировал заранее. Получателю не нужно опрашивать API, отправителю не нужно знать, что получатель
сделает с событием. У двух сторон разные задачи и разные ошибки, поэтому страница разделена по ролям: маркетплейс
бывает получателем (платёжный шлюз, служба доставки) и отправителем (уведомления продавцам и партнёрам).
Подпись и защита разобраны в [Webhook Security](security/index.md), повторы — в
[Webhook Retry Logic](retry-logic/index.md).

Сверено со спецификацией Standard Webhooks 1.0.0, документацией Stripe (Webhooks, Manage webhook endpoints) и GitHub
(Webhooks) (декабрь 2026). Код на странице не запускался.

## Что гарантирует вебхук

| Свойство | Что на самом деле |
| --- | --- |
| Доставка | At-least-once: при таймауте отправитель повторит, получатель увидит дубликат |
| Порядок | Не гарантирован: повтор старого события приходит после нового |
| Задержка | От миллисекунд до суток, если получатель лежал и работают повторы |
| Полнота | Событие может не дойти вовсе: окно повторов закончилось, эндпоинт отключён |
| Подлинность | Только если получатель проверяет подпись |

Отсюда три обязательства получателя: дедупликация, независимость от порядка, сверка через API. И три обязательства
отправителя: стабильный идентификатор события, повторы, журнал доставок.

## Запрос

Пример в формате [Standard Webhooks](#standard-webhooks):

```http
POST /webhooks/marketplace HTTP/1.1
Host: partner.example.com
Content-Type: application/json
User-Agent: Marketplace-Webhooks/1.0
webhook-id: msg_2KWPBgLlAfxdpx2AI54pPJ85f4W
webhook-timestamp: 1674087231
webhook-signature: v1,K5oZfzN95Z9UVu1EsfQmfVNQhnkZ2pj9o9NDN/H/pI4=

{"type":"order.paid","timestamp":"2023-01-19T00:13:51Z","data":{"order_id":1001,"amount":"45000.00"}}
```

Два подхода к телу:

| | Полное событие (snapshot) | Тонкое событие (thin) |
| --- | --- | --- |
| В теле | Состояние объекта на момент события | Тип события и идентификатор объекта |
| Получателю нужен API | Нет | Да, за актуальным состоянием |
| Устаревшие данные при нарушении порядка | Возможны | Нет: состояние читается в момент обработки |
| Чувствительные данные в теле | Да | Нет |

Stripe поддерживает оба формата и для новых интеграций рекомендует тонкие события. Для событий о деньгах и статусах
тонкий формат снимает большую часть проблем с порядком.

## Отправитель

### Схема доставки

```text
бизнес-транзакция --> webhook_messages (в той же транзакции)
                          |
                          v
                 очередь доставки --> воркер --POST--> URL клиента
                          ^               |
                          |               v
                  повтор по расписанию  webhook_attempts (журнал)
```

- Событие записывают в таблицу в той же транзакции, что и изменение данных, и только потом ставят задачу доставки
  (transactional outbox). Отправка HTTP-запроса из транзакции или до её фиксации даёт вебхук о заказе, которого нет.
- Доставка идёт из очереди, не из пользовательского запроса: чужой эндпоинт отвечает секунды или не отвечает совсем.
- На каждую пару «событие — эндпоинт» своя задача: у клиента может быть несколько эндпоинтов, падать они должны
  независимо.
- Идентификатор события создаётся один раз и не меняется при повторах — по нему получатель отбрасывает дубликаты.

```sql
CREATE TABLE webhook_endpoints (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    merchant_id bigint NOT NULL,
    url         text NOT NULL,
    secret      text NOT NULL,
    event_types text[] NOT NULL,
    status      text NOT NULL DEFAULT 'active',
    disabled_at timestamptz
);

CREATE TABLE webhook_messages (
    id          text PRIMARY KEY,
    endpoint_id bigint NOT NULL REFERENCES webhook_endpoints (id),
    type        text NOT NULL,
    payload     jsonb NOT NULL,
    status      text NOT NULL DEFAULT 'pending',
    attempts    int NOT NULL DEFAULT 0,
    next_try_at timestamptz,
    created_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE webhook_attempts (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    message_id    text NOT NULL REFERENCES webhook_messages (id),
    attempted_at  timestamptz NOT NULL DEFAULT now(),
    status_code   int,
    error         text,
    duration_ms   int NOT NULL,
    response_head text
);
```

### Задача доставки

```php
final class DeliverWebhook implements ShouldQueue
{
    use Queueable;

    public function __construct(private readonly string $messageId) {}

    public function handle(WebhookSigner $signer, SafeUrlResolver $resolver, DeliveryPolicy $policy): void
    {
        $message = WebhookMessage::with('endpoint')->findOrFail($this->messageId);
        if ($message->status !== 'pending' || $message->endpoint->status !== 'active') {
            return;
        }

        $body = json_encode($message->payload, JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
        $timestamp = time();
        $target = $resolver->resolve($message->endpoint->url);
        $startedAt = microtime(true);

        try {
            $response = Http::connectTimeout(5)
                ->timeout(15)
                ->withoutRedirecting()
                ->withOptions(['curl' => [CURLOPT_RESOLVE => [$target->curlResolveEntry()]]])
                ->withHeaders([
                    'webhook-id' => $message->id,
                    'webhook-timestamp' => (string) $timestamp,
                    'webhook-signature' => $signer->sign($message->endpoint, $message->id, $timestamp, $body),
                ])
                ->withBody($body, 'application/json')
                ->post($message->endpoint->url);

            $policy->record($message, $response->status(), null, $startedAt);
        } catch (ConnectionException $exception) {
            $policy->record($message, null, $exception->getMessage(), $startedAt);
        }
    }
}
```

`WebhookSigner`, `SafeUrlResolver` и `DeliveryPolicy` — классы приложения. Существенное в примере:

- Тело сериализуется один раз, и подписываются те же байты, что уходят в запрос. Подпись новая на каждую попытку,
  потому что в неё входит время (см. [Security](security/index.md)).
- `SafeUrlResolver` проверяет адрес и возвращает IP, с которым затем соединяется curl. Это защита от SSRF: URL
  задаёт клиент, а запрос идёт из внутренней сети. Редиректы отключены по той же причине. Подробно — в
  [Security](security/index.md#ssrf-отправитель-вызывает-чужой-url) и на странице
  [SSRF](../../security/application-security/ssrf/index.md).
- Таймаут ограничен. Standard Webhooks рекомендует 15–30 секунд, GitHub обрывает доставку через 10 секунд.
- Тело ответа получателя не читают сверх небольшого префикса и клиенту в интерфейсе целиком не показывают.
- `DeliveryPolicy::record` пишет попытку в журнал и решает, что дальше: успех, повтор по расписанию или остановка.
  Правила — в [Retry Logic](retry-logic/index.md). Задача очереди при этом завершается успешно: расписанием
  повторов управляет таблица, а не счётчик попыток очереди.

### Журнал и управление эндпоинтом

Клиенту нужен интерфейс или API, где видно: какие события отправлялись, с каким статусом ответил его сервер, когда
следующая попытка. Без этого каждая проблема интеграции превращается в обращение в поддержку.

- Журнал попыток с кодом ответа, длительностью и началом тела ответа.
- Ручной повтор одного события и повтор всех неудачных за период.
- Тестовое событие по кнопке, чтобы проверить подпись без настоящего заказа.
- Подписка на типы событий: эндпоинт получает только выбранные.
- Статус эндпоинта и причина отключения; включение обратно — действием клиента.
- API списка событий, по которому получатель может свериться (см. ниже).

Срок хранения журнала объявляют явно. У Stripe ручной повтор из панели доступен 15 дней после события, через CLI —
30 дней, а список событий через API отдаёт последние 30 дней.

## Получатель

### Принять, сохранить, ответить

Обработчик делает четыре вещи и ничего больше: проверяет подпись, сохраняет событие, ставит задачу, отвечает `2xx`.
Вся бизнес-логика — в задаче очереди.

```php
Route::post('/webhooks/partner', ReceivePartnerWebhook::class)
    ->middleware(VerifyWebhookSignature::class);
```

```php
final class ReceivePartnerWebhook
{
    public function __invoke(Request $request): Response
    {
        $messageId = (string) $request->header('webhook-id');

        $inserted = DB::table('webhook_inbox')->insertOrIgnore([
            'provider' => 'partner',
            'message_id' => $messageId,
            'type' => (string) $request->json('type'),
            'payload' => $request->getContent(),
            'received_at' => now(),
        ]);

        if ($inserted === 1) {
            ProcessPartnerWebhook::dispatch($messageId);
        }

        return response()->noContent();
    }
}
```

- Маршрут лежит в `routes/api.php`, вне группы `web`: внешнему сервису неоткуда взять CSRF-токен и сессию.
- Отправитель ждёт недолго: GitHub считает доставку неудачной через 10 секунд, Stripe требует вернуть `2xx` до любой
  сложной логики. Синхронная обработка в пик (начало месяца, распродажа) приводит к таймаутам, повторам и ещё
  большей нагрузке.
- На `webhook_inbox (provider, message_id)` стоит уникальный индекс. `insertOrIgnore` возвращает число вставленных
  строк: `0` означает дубликат, на него отвечают тем же `2xx`. Ответ ошибкой на дубликат заставит отправителя
  повторять его дальше.
- Если запись в таблицу не удалась — ответ `5xx`, отправитель повторит. Отвечать `2xx`, не сохранив событие, нельзя.
- Между вставкой и `dispatch` процесс может упасть. Таблица — источник истины: задача по расписанию подбирает
  строки без отметки об обработке старше нескольких минут.
- Middleware проверки подписи — в [Security](security/index.md#получатель-проверка-подписи).

### Дедупликация

| Где | Как | Когда подходит |
| --- | --- | --- |
| Таблица, уникальный индекс | `INSERT ... ON CONFLICT DO NOTHING` | По умолчанию; заодно журнал входящих |
| Redis | `SET webhook:{provider}:{id} 1 NX EX 259200` | Высокий поток, потеря ключа некритична |
| Идемпотентность самой операции | Переход статуса с проверкой текущего | В дополнение, а не вместо |

Срок хранения идентификаторов должен быть больше окна повторов отправителя: при трёх сутках повторов ключ с TTL в час
пропустит дубликат. Идентификатор события ловит повторную доставку того же события, но не два разных события об одном
и том же; Stripe для таких случаев советует сверять идентификатор объекта вместе с типом события. Общая схема — в
[Idempotent Consumer](../../distributed-systems/distributed-transactions/idempotent-consumer/index.md) и
[Idempotency](../api-design/idempotency/index.md).

### Порядок не гарантирован

`order.paid` может прийти раньше `order.created`, а повтор вчерашнего `order.updated` — после сегодняшнего. Stripe
прямо пишет, что порядок доставки не гарантирует и что поле времени создания для упорядочивания не годится.

- Обработчик события читает актуальное состояние объекта через API отправителя и применяет его целиком. Это
  самый надёжный вариант, и тонкие события к нему подталкивают.
- Если состояние берут из тела — сравнивают версию или время изменения объекта с сохранённым и отбрасывают старое.
- Переходы статусов проверяют по конечному автомату: событие, ведущее в недопустимый переход, не применяют.
- События об одном объекте обрабатывают последовательно (блокировка по идентификатору объекта), иначе два воркера
  применят их в произвольном порядке уже внутри получателя.

### Сверка через API

Вебхук ускоряет реакцию, но не заменяет знание о состоянии. Событие теряется, если получатель лежал дольше окна
повторов, эндпоинт отключили, релиз сломал обработчик или отправитель не смог создать событие.

- Периодическая задача запрашивает у отправителя объекты в незавершённых статусах (платёж «ожидает» дольше N минут) и
  доводит их до актуального состояния.
- После простоя — запрос списка недоставленных событий. У Stripe это `GET /v1/events` с `delivery_success=false`.
- GitHub неудачные доставки автоматически не повторяет: их находят через API доставок и переотправляют сами.
- Сверка и вебхук вызывают один и тот же идемпотентный обработчик состояния.

## Standard Webhooks

Открытая спецификация формата вебхуков: общие заголовки, подпись и рекомендации по доставке, чтобы получатель
проверял вебхуки разных отправителей одной библиотекой.

| Элемент | Значение |
| --- | --- |
| `webhook-id` | Уникальный идентификатор сообщения, одинаковый при повторах; ключ дедупликации |
| `webhook-timestamp` | Время попытки, целое число секунд Unix |
| `webhook-signature` | Одна или несколько подписей через пробел, каждая с префиксом версии |
| Подпись `v1` | base64(HMAC-SHA256) от строки `msg_id.timestamp.payload` |
| Подпись `v2a` | ed25519 от SHA-256 строки `endpoint_id.msg_id.timestamp.payload`; `v1a` объявлена устаревшей |
| Секрет | 24–64 случайных байта в base64 с префиксом `whsec_`, свой на каждый эндпоинт |
| Тело | JSON с полями `type`, `timestamp` (ISO 8601) и `data`; рекомендуемый размер — до 20 КБ |
| Ответ | `2xx` — успех; `3xx` — ошибка, редиректы не выполняются; `410` — отключить эндпоинт |

## Что делают провайдеры

| | Stripe | GitHub | Standard Webhooks |
| --- | --- | --- | --- |
| Заголовок подписи | `Stripe-Signature: t=…,v1=…` | `X-Hub-Signature-256: sha256=…` | `webhook-signature: v1,…` |
| Что подписано | `timestamp.тело` | Только тело | `id.timestamp.тело` |
| Идентификатор события | Поле `id` в теле | `X-GitHub-Delivery` | `webhook-id` |
| Автоматические повторы | До трёх суток с экспоненциальной задержкой | Нет | Рекомендованы, несколько суток |
| Таймаут ответа | «Быстро вернуть 2xx» | 10 секунд | Рекомендация 15–30 секунд |
| Порядок | Не гарантирован | В документации не описан | Не гарантирован |

## Чек-лист

Отправитель:

- событие пишется в транзакции с данными, доставка идёт из очереди;
- подпись с меткой времени, секрет на эндпоинт, ротация без простоя;
- URL клиента проверяется от SSRF при регистрации и при каждой отправке, редиректы выключены;
- повторы с разбросом, общее окно, отключение эндпоинта с уведомлением;
- журнал попыток и ручной повтор доступны клиенту.

Получатель:

- подпись проверяется по сырому телу, метка времени — в пределах допуска;
- ответ `2xx` сразу после сохранения, обработка в очереди;
- дедупликация по идентификатору события, срок хранения больше окна повторов;
- обработчик не зависит от порядка событий;
- есть сверка через API и процедура на случай простоя.

## См. также

- [Webhook Security](security/index.md), [Webhook Retry Logic](retry-logic/index.md).
- [SSRF](../../security/application-security/ssrf/index.md).
- [Idempotency](../api-design/idempotency/index.md),
  [Idempotent Consumer](../../distributed-systems/distributed-transactions/idempotent-consumer/index.md),
  [Delivery Semantics](../../distributed-systems/distributed-transactions/delivery-semantics/index.md).
- [Retry Patterns](../../infrastructure/resilience/retry-patterns/index.md).
- [Realtime](../realtime/index.md) — доставка событий в браузер.

## Источники

- [Standard Webhooks: спецификация](https://github.com/standard-webhooks/standard-webhooks/blob/main/spec/standard-webhooks.md)
- [Stripe: Receive Stripe events in your webhook endpoint](https://docs.stripe.com/webhooks)
- [Stripe: Manage webhook endpoints](https://docs.stripe.com/events/manage-webhook-endpoints)
- [GitHub: Best practices for using webhooks](https://docs.github.com/en/webhooks/using-webhooks/best-practices-for-using-webhooks)
- [GitHub: Handling failed webhook deliveries](https://docs.github.com/en/webhooks/using-webhooks/handling-failed-webhook-deliveries)
- [GitHub: Validating webhook deliveries](https://docs.github.com/en/webhooks/using-webhooks/validating-webhook-deliveries)
