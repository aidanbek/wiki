# Rate Limiting

Лимит запросов — часть контракта API: клиент должен заранее знать квоту, видеть остаток в ответах и понимать, когда
повторять после отказа. Страница — про эту сторону: заголовки, код ответа, по какому ключу считать, квоты по
тарифам и средства Laravel. Алгоритмы (fixed и sliding window, token bucket, GCRA), реализация на Redis, nginx и
Traefik — в [rate limiting как механизме устойчивости](../../../infrastructure/resilience/rate-limiting/index.md).

Сверено с документацией и исходниками Laravel 13, draft-ietf-httpapi-ratelimit-headers-12 (декабрь 2026). Код на
странице не запускался.

## Ответ при превышении

```http
HTTP/1.1 429 Too Many Requests
Content-Type: application/problem+json
Retry-After: 17
RateLimit-Policy: "per-minute";q=600;w=60
RateLimit: "per-minute";a=0;w=17

{
  "type": "https://api.example.kz/problems/rate-limit-exceeded",
  "title": "Превышен лимит запросов",
  "status": 429,
  "detail": "Лимит 600 запросов в минуту на ключ API исчерпан. Повторите через 17 секунд.",
  "retry_after": 17
}
```

- Код 429 определён в RFC 6585; тело описывает причину, заголовок `Retry-After` — когда повторять.
- `Retry-After` (RFC 9110) принимает число секунд или HTTP-дату. Секунды надёжнее: не зависят от часов клиента.
- Тело — [Problem Details](../problem-details/index.md); клиент различает лимиты по `type`, а не по тексту.
- Ответ 429 должен быть дешёвым: без обращения к базе, без тяжёлых middleware после лимитера.

## Заголовки

Сегодня есть три слоя: стандартный `Retry-After`, де-факто `X-RateLimit-*` и черновик IETF.

| Заголовок | Статус | Значение |
| --- | --- | --- |
| `Retry-After` | RFC 9110 | Через сколько секунд (или в какой момент) повторить |
| `X-RateLimit-Limit` | Де-факто | Квота окна |
| `X-RateLimit-Remaining` | Де-факто | Остаток квоты |
| `X-RateLimit-Reset` | Де-факто | Момент сброса; у одних API это Unix-время, у других — секунды до сброса |
| `RateLimit-Policy` | Черновик IETF | Описание политик: квота, окно, единица |
| `RateLimit` | Черновик IETF | Текущее состояние: остаток и время до конца окна |

Семантика `X-RateLimit-Reset` нигде не закреплена, поэтому её описывают в документации API явно. Laravel отдаёт
Unix-время.

### Черновик IETF

draft-ietf-httpapi-ratelimit-headers на декабрь 2026 — активный Internet-Draft рабочей группы HTTPAPI (версия 12 от
20 ноября 2026), заявленный как Standards Track; RFC не выпущен. Синтаксис менялся от версии к версии, поэтому
клиентам стоит разбирать поля терпимо. В версии 12 поля — списки Structured Fields (RFC 9651):

```http
RateLimit-Policy: "burst";q=100;w=60, "daily";q=10000;w=86400
RateLimit: "burst";a=42;w=17
```

| Поле | Параметр | Смысл |
| --- | --- | --- |
| `RateLimit-Policy` | `q` (обязателен) | Квота политики |
| | `w` | Окно в секундах |
| | `qu` | Единица квоты: `requests` (по умолчанию), `content-bytes`, `concurrent-requests` |
| | `pk` | Ключ раздела (partition key), байтовая последовательность |
| `RateLimit` | `a` (обязателен) | Доступный остаток квоты |
| | `w` | Сколько секунд осталось до конца действующего окна |
| | `c` | Стоимость текущего запроса в единицах квоты |
| | `pk` | Ключ раздела |

Что черновик требует от сторон:

- Положительный остаток — не обещание: клиент не должен считать его гарантией обслуживания или SLA.
- Если в ответе есть и `Retry-After`, и `RateLimit`, приоритет у `Retry-After`; он не должен указывать на момент
  раньше конца действующего окна.
- Код ответа черновик не навязывает; для превышения квоты рекомендован 429, для временно сниженной ёмкости — 503.
- Отдельное поле `RateLimit-Partition` описывает, по каким измерениям делится квота (`user_id`, `client_id`,
  `method`).

Практический вывод: в новом API отдают `Retry-After` и `X-RateLimit-*` как то, что понимают существующие клиенты и
SDK, а `RateLimit` и `RateLimit-Policy` добавляют параллельно, зафиксировав в документации номер версии черновика.

## 429 или 503

| Ситуация | Код | Что делает клиент |
| --- | --- | --- |
| Клиент исчерпал свою квоту | 429 + `Retry-After` | Ждёт и повторяет; снижает частоту |
| Сервис перегружен и сбрасывает нагрузку независимо от клиента | 503 + `Retry-After` | Повторяет с backoff и jitter |
| Исчерпана суточная квота тарифа | 429 с `type` о квоте | Ждёт сброса или меняет тариф; повтор через минуту бесполезен |
| Запрещённое действие (ключ заблокирован за злоупотребление) | 403 | Не повторяет |

Различие важно для мониторинга и для клиента: 429 означает «исправь своё поведение», 503 — «проблема на стороне
сервера». nginx по умолчанию отвечает на превышение `limit_req` кодом 503 — его меняют на 429 директивой
`limit_req_status`. Коды состояния в целом — в [HTTP](../../http/index.md).

## По какому ключу считать

| Ключ | Когда подходит | Подводные камни |
| --- | --- | --- |
| IP-адрес | Анонимные запросы, вход, регистрация | Общий адрес у офиса, мобильного оператора, CGNAT; подмена `X-Forwarded-For` |
| Пользователь | Авторизованные запросы витрины и кабинета | Лимит считается после аутентификации — её саму нужно защищать по IP |
| Ключ API или `client_id` | Интеграции, партнёрские API | Один ключ на несколько инсталляций клиента делит квоту между ними |
| Арендатор (продавец, организация) | Квота тарифа на всю организацию | Один активный сотрудник съедает лимит остальных |
| Ключ и группа эндпоинтов | Дорогие операции: поиск, экспорт, импорт прайса | Больше счётчиков; квоты сложнее объяснить |
| Бизнес-атрибут (телефон, e-mail) | Отправка OTP, сброс пароля | Атакующий блокирует чужой номер — нужен ещё лимит по IP |

IP за прокси. Приложение за ingress видит адрес балансировщика. Настоящий адрес берут из `X-Forwarded-For`, но
только от доверенных прокси: заголовок клиент может прислать сам. Берут последний адрес, добавленный доверенной
цепочкой, а не первый в списке. В Laravel `$request->ip()` учитывает заголовок после настройки доверенных прокси:

```php
<?php

use Illuminate\Foundation\Configuration\Middleware;

return Application::configure(basePath: dirname(__DIR__))
    ->withMiddleware(function (Middleware $middleware): void {
        $middleware->trustProxies(at: ['10.0.0.0/8']);
        $middleware->throttleWithRedis();
    })
    ->create();
```

Для IPv6 лимит считают по префиксу /64: один клиент распоряжается целой подсетью адресов.

Обычно лимитов несколько и они вложены: общий потолок по IP на ingress, квота по пользователю или ключу в
приложении, отдельные жёсткие лимиты на вход и отправку SMS.

## Laravel: RateLimiter и throttle

Лимитеры объявляют в `boot` провайдера, к маршрутам подключают middleware `throttle:имя`.

```php
<?php

declare(strict_types=1);

namespace App\Providers;

use Illuminate\Cache\RateLimiting\Limit;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\RateLimiter;
use Illuminate\Support\ServiceProvider;

final class AppServiceProvider extends ServiceProvider
{
    public function boot(): void
    {
        RateLimiter::for('api', function (Request $request) {
            $user = $request->user();

            if ($user === null) {
                return Limit::perMinute(60)->by('ip:'.$request->ip());
            }

            return [
                Limit::perMinute($user->plan->requestsPerMinute())->by('minute:'.$user->id),
                Limit::perDay($user->plan->requestsPerDay())->by('day:'.$user->id),
            ];
        });

        RateLimiter::for('login', function (Request $request) {
            return [
                Limit::perMinute(20)->by('ip:'.$request->ip()),
                Limit::perMinute(5)->by('login:'.mb_strtolower((string) $request->input('email'))),
            ];
        });
    }
}
```

```php
<?php

use Illuminate\Support\Facades\Route;

Route::middleware(['auth:sanctum', 'throttle:api'])->group(function () {
    Route::get('/orders', [OrderController::class, 'index']);
});

Route::post('/auth/login', LoginController::class)->middleware('throttle:login');
```

Что делает middleware (по исходникам `ThrottleRequests` в Laravel 13):

- В каждый ответ добавляет `X-RateLimit-Limit` и `X-RateLimit-Remaining`.
- При превышении бросает `ThrottleRequestsException` (429) и добавляет `Retry-After` и `X-RateLimit-Reset`
  (Unix-время). В успешных ответах этих двух заголовков нет.
- Без `by()` ключом служит идентификатор пользователя, а для гостя — домен маршрута и IP.
- Несколько лимитов из массива проверяются по порядку; значения `by()` должны различаться, иначе счётчики сольются.
- `Limit::none()` снимает лимит; `->response(fn (Request $request, array $headers) => ...)` заменяет ответ;
  `->after(fn (Response $response) => ...)` считает только те запросы, чей ответ подошёл под условие (например,
  только 404 — против перебора идентификаторов).

По умолчанию счётчики лежат в хранилище кэша и это фиксированное окно. `throttleWithRedis()` переключает middleware
на `ThrottleRequestsWithRedis`, который считает на стороне Redis; детали реализации — в
[Redis в Laravel](../../../databases/nosql/key-value/redis/laravel/index.md).

Ответ в формате Problem Details отдают через общий обработчик исключений: `ThrottleRequestsException` несёт
заголовки, их переносят в ответ. Пример обработчика — на странице [об ошибках](../errors/index.md).

Заголовки черновика IETF Laravel не отдаёт. Их добавляет небольшой middleware, который стоит снаружи `throttle` и
переводит уже посчитанные значения:

```php
<?php

declare(strict_types=1);

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;

final class AddRateLimitFields
{
    public function handle(Request $request, Closure $next, string $policy, int $window): Response
    {
        $response = $next($request);
        $limit = $response->headers->get('X-RateLimit-Limit');
        $remaining = $response->headers->get('X-RateLimit-Remaining');

        if ($limit === null || $remaining === null) {
            return $response;
        }

        $response->headers->set('RateLimit-Policy', sprintf('"%s";q=%d;w=%d', $policy, $limit, $window));
        $response->headers->set('RateLimit', sprintf('"%s";a=%d', $policy, $remaining));

        return $response;
    }
}
```

При нескольких лимитах `throttle` показывает в `X-RateLimit-*` тот, у которого остаток меньше, поэтому имя политики
и окно в таком middleware верны только для маршрутов с одним лимитом.

## Квоты по тарифам

| Тариф | В минуту | В сутки | Импорт прайса | Параллельных экспортов |
| --- | --- | --- | --- | --- |
| Без ключа (по IP) | 60 | — | — | — |
| Базовый | 300 | 50 000 | 4 в час | 1 |
| Расширенный | 1 200 | 500 000 | 20 в час | 3 |
| Партнёрский | По договору | По договору | По договору | По договору |

- Минутный лимит защищает сервис от всплесков, суточный — выражает коммерческую квоту. Это разные политики с
  разными `type` в ошибке: по первой клиент ждёт секунды, по второй — до полуночи или меняет тариф.
- Значения хранят в конфигурации тарифа, а не в коде лимитера; смена тарифа должна действовать без выката.
- Дорогим операциям дают собственный лимит или стоимость больше единицы.
- Длительные операции (экспорт, импорт) ограничивают по числу одновременных, а не по частоте.
- Квоты и поведение при превышении публикуют в документации и в описании ответа 429 в
  [OpenAPI](../documentation/open-api/index.md).

## Что должен делать клиент

- Читать `Retry-After` и не повторять раньше; без заголовка — экспоненциальная задержка с jitter
  ([retry](../../../infrastructure/resilience/retry-patterns/index.md)).
- Следить за остатком и замедляться заранее, а не работать до отказа.
- Не распараллеливать повторы: десять воркеров, одновременно получивших 429, вернутся одновременно.
- Повторять после 429 безопасно для любого метода: запрос отклонён до обработки. Для POST всё равно передают
  [ключ идемпотентности](../idempotency/index.md) — ответ мог потеряться по другой причине.

## Типичные ошибки

- 429 без `Retry-After`: клиент угадывает паузу и чаще всего повторяет сразу.
- Лимит по IP для авторизованного API: офис с одним внешним адресом упирается в лимит одного пользователя.
- Адрес берётся из `X-Forwarded-For` без списка доверенных прокси: лимит обходится подстановкой заголовка.
- Один счётчик на все эндпоинты: фоновая синхронизация клиента съедает квоту оформления заказа.
- Лимит входа только по e-mail: атакующий блокирует вход чужому пользователю.
- Ответ 429 в формате HTML или с телом, отличным от остальных ошибок API.
- Лимиты не описаны в документации и меняются без уведомления интеграторов.

## См. также

- [Rate limiting: алгоритмы и реализация](../../../infrastructure/resilience/rate-limiting/index.md)
- [Проектирование ошибок](../errors/index.md), [Problem Details](../problem-details/index.md)
- [Redis: команды и атомарность](../../../databases/nosql/key-value/redis/commands-and-atomicity/index.md),
  [Redis в Laravel](../../../databases/nosql/key-value/redis/laravel/index.md)
- [Traefik](../../../infrastructure/web-servers/traefik/index.md) — лимит на ingress и ключ по IP за прокси.
- [Rate limiter (case study)](../../../system-design/case-studies/rate-limiter/index.md)
- [HTTP](../../http/index.md) — коды состояния.

## Источники

- [draft-ietf-httpapi-ratelimit-headers](https://datatracker.ietf.org/doc/draft-ietf-httpapi-ratelimit-headers/)
- [RFC 6585: Additional HTTP Status Codes](https://www.rfc-editor.org/rfc/rfc6585) — 429
- [RFC 9110: HTTP Semantics, Retry-After](https://www.rfc-editor.org/rfc/rfc9110#field.retry-after)
- [RFC 9651: Structured Field Values for HTTP](https://www.rfc-editor.org/rfc/rfc9651)
- [Laravel 13.x: Routing — Rate Limiting](https://laravel.com/docs/13.x/routing#rate-limiting)
- [laravel/framework: ThrottleRequests.php](https://github.com/laravel/framework/blob/13.x/src/Illuminate/Routing/Middleware/ThrottleRequests.php)
