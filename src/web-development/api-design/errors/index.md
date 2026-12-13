# Ошибки и валидация

Ответ с ошибкой — такая же часть контракта, как успешный: клиент ветвится по нему в коде, показывает его
пользователю и присылает в поддержку. Страница описывает, как отобразить доменные ошибки на коды HTTP, какой формат
дать ошибкам валидации, зачем нужны машиночитаемые коды и корреляционный идентификатор и как собрать всё это в
обработчике исключений Laravel. Сам формат тела — [Problem Details](../problem-details/index.md); семантика кодов
состояния — в [HTTP](../../http/index.md).

Сверено с RFC 9457 и документацией Laravel 13 (декабрь 2026). Код на странице не запускался.

## Три адресата одной ошибки

| Адресат | Что ему нужно | Где это в ответе |
| --- | --- | --- |
| Код клиента | Стабильный признак для ветвления | Код HTTP и `type` (или `code`) |
| Пользователь | Понятный текст, привязка к полю формы | `title`, `detail`, `errors[].detail` |
| Разработчик и поддержка | Найти запрос в логах и трассировке | `request_id`, `trace_id` |

Типичная ошибка проектирования — отдать одно поле `message` на всех троих: клиент начинает разбирать текст, и
любая правка формулировки становится ломающим изменением.

## Доменные ошибки и коды HTTP

Код HTTP отвечает на вопрос «что клиенту делать с запросом»: исправить, авторизоваться, повторить позже, сдаться.
Конкретную причину несёт тип проблемы.

| Ситуация | Код | Пример `type` | Повтор без изменений |
| --- | --- | --- | --- |
| Тело не разобрано (битый JSON) | 400 | `malformed-request` | Нет |
| Нет или просрочен токен | 401 | `unauthenticated` | После обновления токена |
| Токен есть, прав нет | 403 | `forbidden` | Нет |
| Ресурса нет либо он чужой и его существование скрывается | 404 | `order-not-found` | Нет |
| Поля не прошли валидацию | 422 | `validation-failed` | Нет |
| Данные корректны, но действие противоречит состоянию | 409 | `order-already-cancelled`, `offer-out-of-stock` | Нет, пока состояние не изменится |
| Версия ресурса устарела (`If-Match` не совпал) | 412 | `precondition-failed` | После перечитывания |
| Ключ идемпотентности уже обрабатывается | 409 | `idempotency-key-in-progress` | Да, позже |
| Превышен лимит запросов | 429 | `rate-limit-exceeded` | Да, после `Retry-After` |
| Ресурс удалён навсегда, версия API отключена | 410 | `api-version-removed` | Нет |
| Необработанное исключение | 500 | `internal-error` | Возможно |
| Внешний сервис ответил ошибкой | 502 | `upstream-error` | Да, с backoff |
| Сервис перегружен или на обслуживании | 503 | `service-unavailable` | Да, после `Retry-After` |
| Внешний сервис не ответил вовремя | 504 | `upstream-timeout` | Да, с backoff |

Правила, по которым решаются спорные случаи:

- 422 — когда запрос синтаксически верен, но значения не прошли проверку, которую можно выполнить по самому
  запросу и справочникам. 409 — когда тот же запрос был бы принят при другом состоянии системы: заказ уже отменён,
  остаток закончился, e-mail занят.
- Нарушение бизнес-правила не является 400 и не является 500. «Нельзя отменить отгруженный заказ» — ожидаемый
  исход, у него свой тип и код 409.
- 404 вместо 403 отдают, когда сам факт существования ресурса — информация: чужой заказ неотличим от
  несуществующего.
- 5xx означает «клиент ни при чём». Ошибка валидации с кодом 500 или сбой базы с кодом 400 ломают повторы на
  стороне клиента и алерты на стороне сервера.
- Ответ `200 OK` с телом `{"success": false}` скрывает ошибку от кэшей, прокси, метрик и HTTP-клиентов; так не
  делают.

Отображение живёт в HTTP-слое. Доменное исключение знает причину (`OrderAlreadyCancelled`), но не знает про коды
ответа; таблица соответствия — одна на приложение.

## Машиночитаемый код ошибки

Клиенту нужен стабильный идентификатор причины. Вариантов два, и их не смешивают.

| Вариант | Пример | Особенности |
| --- | --- | --- |
| URI в `type` | `https://api.example.kz/problems/offer-out-of-stock` | Штатный механизм RFC 9457; URI может вести на документацию |
| Расширение `code` | `"code": "OFFER_OUT_OF_STOCK"` | Короче в коде клиента; `type` тогда `about:blank` или общий |

Требования к кодам одинаковы:

- Код — часть контракта: не переименовывается и не меняет смысл. Новые коды добавляются, старые выводятся по
  правилам [версионирования](../versioning/index.md).
- Код называет причину в терминах предметной области, а не место в коде (`OrderService.cancel.failed`).
- Все коды перечислены в документации с описанием, HTTP-статусом и ожидаемой реакцией клиента.
- Клиент обязан иметь ветку по умолчанию: новый код — совместимое изменение только при этом условии.
- Параметры ошибки передаются отдельными полями (`available_quantity`, `retry_after`), а не внутри текста.

## Ошибки валидации

По умолчанию Laravel отвечает на `ValidationException` кодом 422 и телом:

```json
{
  "message": "The team name field must be a string. (and 4 more errors)",
  "errors": {
    "team_name": ["The team name field must be a string."],
    "users.0.email": ["The users.0.email field is required."]
  }
}
```

Problem Details с расширением `errors` по образцу RFC 9457:

```json
{
  "type": "https://api.example.kz/problems/validation-failed",
  "title": "Запрос не прошёл проверку",
  "status": 422,
  "detail": "Исправьте 2 поля и повторите запрос.",
  "request_id": "01JEZ3M8K2T9Q4W7XN5C6R1VBD",
  "errors": [
    {"pointer": "/team_name", "code": "string", "detail": "Название команды должно быть строкой."},
    {"pointer": "/users/0/email", "code": "required", "detail": "Укажите e-mail."}
  ]
}
```

| | Формат Laravel по умолчанию | Problem Details с `errors` |
| --- | --- | --- |
| Тип содержимого | `application/json` | `application/problem+json` |
| Адрес поля | Ключ с точками: `users.0.email` | JSON Pointer (RFC 6901): `/users/0/email` |
| Причина | Только текст | Код правила и текст |
| Единообразие с другими ошибками | Отдельный формат для 422 | Тот же объект, что у остальных ошибок |
| Поддержка клиентами | Понимают Inertia, Precognition, готовые формы | Общие библиотеки Problem Details |

Если API обслуживает только собственный фронтенд на готовых компонентах Laravel, формат по умолчанию оставляют.
Для публичного API и для нескольких сервисов с общими клиентами берут единый формат. Смена формата в работающем
API — ломающее изменение.

Что закладывают в формат:

- Возвращаются все ошибки сразу, а не первая: пользователь исправляет форму за один проход.
- Адрес указывает на место в теле запроса. Для параметров строки запроса и заголовков используют другое поле
  (`parameter`, `header`), не выдавая их за JSON Pointer.
- Код правила (`required`, `max`, `unique`) позволяет клиенту показать собственный локализованный текст.
- Текст локализуется по `Accept-Language`; ветвиться по тексту клиент не должен.
- Ошибка, относящаяся к запросу целиком («дата начала позже даты конца»), привязывается к одному из полей или
  идёт с пустым указателем.

## Корреляционный идентификатор

Идентификатор запроса связывает ответ, который видит клиент, с записями в логах, событием в Sentry и трассой.

- Входящий `X-Request-Id` принимают от доверенного источника (ingress, соседний сервис) и проверяют формат; иначе
  генерируют свой. Произвольная строка от клиента в логах — канал для инъекций.
- Идентификатор возвращают в заголовке ответа всегда, а в теле ошибки — дополнительно: тело чаще попадает в
  обращение в поддержку, чем заголовки.
- Его передают дальше: в исходящие HTTP-запросы, в заголовки сообщений шины, в контекст задач очереди.
- При распределённой трассировке стандартный носитель — заголовок `traceparent` (W3C Trace Context); `trace_id`
  из него кладут в ответ вместо или вместе с собственным идентификатором
  ([OpenTelemetry](../../../infrastructure/observability/tracing/opentelemetry/index.md)).

```php
<?php

declare(strict_types=1);

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Context;
use Illuminate\Support\Str;
use Symfony\Component\HttpFoundation\Response;

final class AssignRequestId
{
    public function handle(Request $request, Closure $next): Response
    {
        $incoming = (string) $request->headers->get('X-Request-Id', '');
        $requestId = preg_match('/^[A-Za-z0-9\-]{16,64}$/', $incoming) === 1 ? $incoming : (string) Str::ulid();

        Context::add('request_id', $requestId);

        $response = $next($request);
        $response->headers->set('X-Request-Id', $requestId);

        return $response;
    }
}
```

`Context` добавляет значение ко всем записям лога запроса и переносит его в задачи очереди, поставленные во время
запроса. Middleware ставят первым в глобальном стеке, чтобы идентификатор был и у ошибок других middleware.

## Обработчик исключений Laravel

Отображение исключений в ответы настраивается в `bootstrap/app.php` через `withExceptions`. Замыкание `render`
выбирается по типу первого аргумента; если оно ничего не вернуло, срабатывает стандартная отрисовка.

```php
<?php

use App\Domain\Shared\DomainException;
use App\Http\Problems\ProblemFactory;
use Illuminate\Foundation\Application;
use Illuminate\Foundation\Configuration\Exceptions;
use Illuminate\Http\Exceptions\ThrottleRequestsException;
use Illuminate\Http\Request;
use Illuminate\Validation\ValidationException;
use Symfony\Component\HttpKernel\Exception\HttpExceptionInterface;

return Application::configure(basePath: dirname(__DIR__))
    ->withExceptions(function (Exceptions $exceptions): void {
        $exceptions->shouldRenderJsonWhen(
            fn (Request $request, Throwable $e) => $request->is('api/*') || $request->expectsJson(),
        );

        $exceptions->dontReport([DomainException::class]);

        $exceptions->render(function (ValidationException $e, Request $request) {
            if ($request->is('api/*')) {
                return ProblemFactory::validation($e);
            }
        });

        $exceptions->render(function (DomainException $e, Request $request) {
            if ($request->is('api/*')) {
                return ProblemFactory::domain($e);
            }
        });

        $exceptions->render(function (ThrottleRequestsException $e, Request $request) {
            if ($request->is('api/*')) {
                return ProblemFactory::http($e, 'rate-limit-exceeded')->withHeaders($e->getHeaders());
            }
        });

        $exceptions->render(function (HttpExceptionInterface $e, Request $request) {
            if ($request->is('api/*')) {
                return ProblemFactory::http($e);
            }
        });

        $exceptions->render(function (Throwable $e, Request $request) {
            if ($request->is('api/*') && ! config('app.debug')) {
                return ProblemFactory::internal();
            }
        });
    })
    ->create();
```

Фабрика собирает ответы; таблица соответствия доменных исключений кодам лежит в ней же.

```php
<?php

declare(strict_types=1);

namespace App\Http\Problems;

use App\Domain\Catalog\OfferOutOfStock;
use App\Domain\Orders\OrderAlreadyCancelled;
use App\Domain\Orders\OrderNotFound;
use App\Domain\Shared\DomainException;
use Illuminate\Http\JsonResponse;
use Illuminate\Support\Facades\Context;
use Illuminate\Validation\ValidationException;
use Symfony\Component\HttpFoundation\Response;
use Symfony\Component\HttpKernel\Exception\HttpExceptionInterface;

final class ProblemFactory
{
    private const BASE = 'https://api.example.kz/problems/';

    public static function domain(DomainException $e): JsonResponse
    {
        [$status, $slug] = match (true) {
            $e instanceof OrderNotFound => [404, 'order-not-found'],
            $e instanceof OrderAlreadyCancelled => [409, 'order-already-cancelled'],
            $e instanceof OfferOutOfStock => [409, 'offer-out-of-stock'],
            default => [409, 'business-rule-violated'],
        };

        return self::make($status, $slug, $e->title(), $e->getMessage(), $e->problemContext());
    }

    public static function validation(ValidationException $e): JsonResponse
    {
        $errors = [];

        foreach ($e->validator->failed() as $field => $rules) {
            $messages = $e->validator->errors()->get($field);

            foreach (array_keys($rules) as $index => $rule) {
                $errors[] = [
                    'pointer' => '/'.str_replace(['~', '/', '.'], ['~0', '~1', '/'], $field),
                    'code' => mb_strtolower($rule),
                    'detail' => $messages[$index] ?? $messages[0] ?? '',
                ];
            }
        }

        return self::make(422, 'validation-failed', 'Запрос не прошёл проверку', null, ['errors' => $errors]);
    }

    public static function http(HttpExceptionInterface $e, ?string $slug = null): JsonResponse
    {
        $status = $e->getStatusCode();

        return self::make($status, $slug, Response::$statusTexts[$status] ?? 'Error', null, []);
    }

    public static function internal(): JsonResponse
    {
        return self::make(500, 'internal-error', 'Внутренняя ошибка', null, []);
    }

    /**
     * @param array<string, mixed> $extensions
     */
    private static function make(int $status, ?string $slug, string $title, ?string $detail, array $extensions): JsonResponse
    {
        $body = array_filter([
            'type' => $slug === null ? 'about:blank' : self::BASE.$slug,
            'title' => $title,
            'status' => $status,
            'detail' => $detail,
            'request_id' => Context::get('request_id'),
        ], fn (mixed $value): bool => $value !== null) + $extensions;

        return new JsonResponse($body, $status, ['Content-Type' => 'application/problem+json']);
    }
}
```

Пояснения к коду:

- `DomainException` здесь — базовый класс приложения с методами `title()` и `problemContext()` (параметры ошибки
  для клиента), а не встроенный `\DomainException`.
- `ModelNotFoundException` к моменту отрисовки уже превращено в `NotFoundHttpException`, поэтому попадает в ветку
  `HttpExceptionInterface`.
- `failed()` возвращает сработавшие правила по полям с именами в StudlyCase; сопоставление правила с текстом по
  индексу приблизительное и годится, пока на поле срабатывает по одному правилу. При `bail` это всегда так.
- Ошибки 4xx в Sentry не отправляются (`dontReport`); 5xx отправляются стандартным механизмом. Иначе шум от
  ошибок валидации закрывает настоящие сбои.
- В ветке 500 клиент получает только общий текст и `request_id`. Текст исключения, SQL и стек остаются в логах:
  в ответе это утечка устройства системы.
- Порядок регистрации `render` важен: более конкретные типы идут раньше `Throwable`.

Ошибки, возникшие до приложения (502 от ingress, 413 от nginx, 504 по таймауту прокси), приходят в формате
веб-сервера. Клиент должен переживать ответ с ошибкой без JSON-тела; для nginx и Traefik можно настроить
собственные страницы ошибок в том же формате.

## Типичные ошибки

- Клиент вынужден разбирать `message`, потому что другого признака причины нет.
- Разный формат ошибок у разных эндпоинтов или сервисов одного API.
- 500 на предсказуемые ситуации: не найдена модель, нарушено уникальное ограничение, гонка за остаток.
- Текст исключения базы данных в ответе.
- Ошибки валидации возвращаются по одной.
- `request_id` есть в логах, но не возвращается клиенту — поддержка не может найти запрос по обращению.
- Ошибки не описаны в спецификации OpenAPI: у операции перечислен только ответ 200.

## См. также

- [Problem Details](../problem-details/index.md) — формат тела, поля, расширения.
- [Rate limiting](../rate-limiting/index.md), [Idempotency keys](../idempotency/index.md),
  [Versioning](../versioning/index.md)
- [HTTP](../../http/index.md), [REST](../../rest/index.md)
- [Error tracking](../../../infrastructure/observability/error-tracking/index.md),
  [Logging](../../../infrastructure/observability/logging/index.md),
  [OpenTelemetry](../../../infrastructure/observability/tracing/opentelemetry/index.md)

## Источники

- [RFC 9457: Problem Details for HTTP APIs](https://www.rfc-editor.org/rfc/rfc9457)
- [RFC 9110: HTTP Semantics, Status Codes](https://www.rfc-editor.org/rfc/rfc9110#name-status-codes)
- [RFC 6901: JSON Pointer](https://www.rfc-editor.org/rfc/rfc6901)
- [W3C Trace Context](https://www.w3.org/TR/trace-context/)
- [Laravel 13.x: Error Handling](https://laravel.com/docs/13.x/errors)
- [Laravel 13.x: Validation — Validation Error Response Format](https://laravel.com/docs/13.x/validation#validation-error-response-format)
- [Laravel 13.x: Context](https://laravel.com/docs/13.x/context)
