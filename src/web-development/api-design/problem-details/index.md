# Problem Details (RFC 9457)

Problem Details — стандартный машиночитаемый формат тела ошибки HTTP API: JSON-объект с типом
`application/problem+json` и фиксированным набором полей, к которому каждый API добавляет свои. Страница — про
сам формат: поля, расширения, ошибки валидации, тип содержимого, реализацию в Laravel и разбор на стороне
клиента. Какой код HTTP отдавать на какую доменную ошибку, коды ошибок и корреляционный идентификатор — в
[ошибках и валидации](../errors/index.md).

Сверено с RFC 9457, реестром IANA HTTP Problem Types, документацией и исходниками Laravel 13 (декабрь 2026). Код на
странице не запускался.

## RFC 9457 и RFC 7807

RFC 9457 заменил RFC 7807 (obsoletes). Формат не изменился: ответ, корректный по 7807, корректен и по 9457.
Изменения из приложения D:

| Что добавлено | Суть |
| --- | --- |
| Реестр типов проблем (раздел 4.2) | Реестр IANA для общих `type`; типы конкретных приложений туда не вносят |
| Несколько проблем (раздел 3) | Как отдавать ответ, когда проблем больше одной |
| Неразыменуемые URI в `type` (раздел 3.1.1) | Можно использовать URI, по которому ничего не открывается |

Ссылаться в документации и коде стоит на 9457: 7807 помечен как устаревший.

## Поля

| Поле | Тип | Смысл | Правила |
| --- | --- | --- | --- |
| `type` | URI | Тип проблемы, главный признак для клиента | Нет поля — значит `about:blank`; лучше абсолютный URI |
| `status` | число | Код HTTP, который выдал сервер | Совпадает с кодом ответа; справочное поле |
| `title` | строка | Короткое название типа | Не меняется от случая к случаю, кроме локализации |
| `detail` | строка | Объяснение этого случая | Помогает исправить запрос; в коде не разбирается |
| `instance` | URI | Идентификатор этого возникновения | Ссылка на детали или непрозрачный идентификатор |

Поле с неподходящим типом значения (например, `status` строкой) потребитель обязан игнорировать. Относительные URI
в `type` и `instance` разрешаются относительно базового URI документа, поэтому RFC рекомендует абсолютные.

`status` дублирует код ответа не для красоты: промежуточный прокси может заменить код, а в логах тело часто
сохраняется отдельно от заголовков. Обратное тоже верно: обобщённые посредники смотрят только на код HTTP, и
`status` его не заменяет.

## Пример ответа

```http
HTTP/1.1 409 Conflict
Content-Type: application/problem+json
Content-Language: ru
X-Request-Id: 01JEZ3M8K2T9Q4W7XN5C6R1VBD

{
  "type": "https://api.example.kz/problems/offer-out-of-stock",
  "title": "Товара нет в нужном количестве",
  "status": 409,
  "detail": "Доступно 2 шт., в заказе 5.",
  "instance": "urn:uuid:5b0f8a6e-2d4c-4b1e-9f37-0c8e6a2d1f45",
  "offer_id": 1042,
  "available_quantity": 2
}
```

- `type` — стабильный идентификатор, по нему клиент ветвится. URI может открывать страницу документации о типе,
  но клиент не должен ходить по нему автоматически.
- `title` и `detail` — для человека, их локализуют по `Accept-Language`.
- `offer_id` и `available_quantity` — расширения: параметры ошибки отдельными полями, а не внутри `detail`.
- `instance` здесь — непрозрачный идентификатор случая; если по нему ничего не открывается, его часто совмещают с
  идентификатором запроса и не заводят два поля с одним смыслом.

## Тип about:blank

`about:blank` означает «у проблемы нет смысла сверх кода HTTP». `title` тогда должен совпадать с текстом статуса
(`Not Found`), допускается локализация. Это единственный тип, зарегистрированный самим RFC 9457, и значение по
умолчанию для ответа без `type`: `{"type": "about:blank", "title": "Not Found", "status": 404}`.

Своё значение `type` заводят, когда клиенту нужно реагировать на причину иначе, чем на код. Для 404 на
несуществующий маршрут хватит `about:blank`; для «заказ уже отменён» и «товара нет» при одном коде 409 нужны
разные типы.

## Каким сделать URI типа

- Абсолютный `https://` на своём домене, лучше с открываемой страницей документации: разработчик клиента увидит
  описание, кликнув по URI из лога.
- Если документации по адресу нет, RFC допускает неразыменуемый URI, например схемы `tag:` (RFC 4151). Он не
  притворяется ссылкой, по которой можно перейти.
- URI — часть контракта: не меняется при переезде документации и не содержит данных конкретного случая
  (`/problems/order-8841-cancelled` — ошибка).

## Расширения

Тип проблемы может определить дополнительные поля. Правило из раздела 3.2: клиент **обязан** игнорировать
расширения, которые не знает. Благодаря этому добавить поле в ответ с ошибкой — совместимое изменение.

- Расширение описывается вместе с типом: в документации у `offer-out-of-stock` есть `available_quantity`.
- Общие для всех ошибок поля (`request_id`, `code`) — тоже расширения; их описывают один раз для всего API.
- Имена — в стиле остального API (`snake_case` или `camelCase`). Если нужен XML-вариант, имена должны быть
  допустимыми именами XML.
- Стандартные поля расширениями не переопределяют: `detail` остаётся строкой, а не объектом.

## Ошибки валидации

RFC 9457 в разделе 3 показывает тип `validation-error` с массивом `errors`, где у каждого элемента есть `detail` и
`pointer` (JSON Pointer на место в теле запроса):

```json
{
  "type": "https://example.net/validation-error",
  "title": "Your request is not valid.",
  "errors": [
    {"detail": "must be a positive integer", "pointer": "#/age"},
    {"detail": "must be 'green', 'red' or 'blue'", "pointer": "#/profile/color"}
  ]
}
```

В примере RFC указатель записан как фрагмент URI (`#/age`), во многих API — как простой JSON Pointer по RFC 6901
(`/age`). Обе формы рабочие; выбирают одну и фиксируют в документации. Это пример, а не стандарт: имя `errors` и
поля его элементов RFC не регистрирует.

Вариант для API на Laravel — с кодом правила и указателем без `#`:

```json
{
  "type": "https://api.example.kz/problems/validation-failed",
  "title": "Запрос не прошёл проверку",
  "status": 422,
  "errors": [
    {"pointer": "/items/0/quantity", "code": "min", "detail": "Количество должно быть не меньше 1."},
    {"pointer": "/delivery/city_id", "code": "exists", "detail": "Город не найден."}
  ]
}
```

Перевод `ValidationException` в этот формат, сравнение с форматом Laravel по умолчанию и правила для параметров
строки запроса — в [ошибках и валидации](../errors/index.md#ошибки-валидации).

## Несколько проблем

HTTP-ответ несёт один код, поэтому RFC рекомендует при проблемах разных типов отдавать самую важную или срочную.
Обобщённый тип «пакет проблем» возможен, но плохо ложится на семантику HTTP. Несколько проблем одного типа
передают расширением, задуманным для этого, — как `errors` у ошибки валидации.

## Реестр IANA

Реестр HTTP Problem Types принимает только общие типы, применимые за пределами одного приложения (политика
Specification Required). На декабрь 2026 там `about:blank` и несколько типов из других RFC и черновиков: например,
`date` и `ohttp-key` из RFC 9458 (Oblivious HTTP) и три типа для полей Digest. Типы своего API в реестр не
вносят — их URI живёт на своём домене.

## Тип содержимого

| Тип | Где применяется |
| --- | --- |
| `application/problem+json` | Основной вариант |
| `application/problem+xml` | XML-сериализация из приложения B, для XML API |

- Ответ с Problem Details отдают с `application/problem+json`, даже если клиент прислал `Accept: application/json`:
  суффикс `+json` говорит, что тело — JSON, и типовые клиенты разбирают его как JSON.
- В Laravel `$request->wantsJson()` считает JSON-ответом и `/json`, и `+json` в первом значении `Accept`, а
  `Response::json()` HTTP-клиента декодирует тело независимо от `Content-Type`.
- Клиенту, который проверяет тип строго (`=== 'application/json'`), нужно учесть оба варианта; надёжнее разбирать
  медиатип и смотреть на суффикс.

## Когда формат не нужен

RFC прямо говорит, где Problem Details лишние:

- Это не инструмент отладки: стек, SQL, имена классов в ответ не попадают. Сведения в `detail` и расширениях
  нужно проверять на утечки.
- Общие ситуации, понятные по одному коду (403 на `PUT`), можно оставить без тела.
- Если у API уже есть подходящий собственный формат ошибок, он, вероятно, лучше: Problem Details не задуман как
  замена форматам конкретных предметных областей.

## Реализация в Laravel

Полная таблица соответствия исключений и кодов —
в [ошибках и валидации](../errors/index.md#обработчик-исключений-laravel).
Здесь — сам объект ответа и страховка, чтобы ни одна ошибка API не ушла в другом формате.

```php
<?php

declare(strict_types=1);

namespace App\Http\Problems;

use Illuminate\Contracts\Support\Responsable;
use Illuminate\Http\JsonResponse;
use JsonSerializable;
use Symfony\Component\HttpFoundation\Response;

final readonly class Problem implements Responsable, JsonSerializable
{
    /**
     * @param array<string, mixed> $extensions
     * @param array<string, string> $headers
     */
    public function __construct(
        public int $status,
        public string $type = 'about:blank',
        public ?string $title = null,
        public ?string $detail = null,
        public ?string $instance = null,
        public array $extensions = [],
        public array $headers = [],
    ) {
    }

    public function jsonSerialize(): array
    {
        return array_filter([
            'type' => $this->type,
            'title' => $this->title ?? Response::$statusTexts[$this->status] ?? null,
            'status' => $this->status,
            'detail' => $this->detail,
            'instance' => $this->instance,
        ], fn (mixed $value): bool => $value !== null) + $this->extensions;
    }

    public function toResponse($request): JsonResponse
    {
        return new JsonResponse($this, $this->status, ['Content-Type' => 'application/problem+json'] + $this->headers);
    }
}
```

`Responsable` позволяет вернуть `Problem` прямо из контроллера, а исключение-обёртка — бросить его из глубины
приложения:

```php
final class ProblemException extends RuntimeException
{
    public function __construct(public readonly Problem $problem)
    {
        parent::__construct($problem->detail ?? $problem->title ?? '');
    }
}
```

В `bootstrap/app.php` — отрисовка этого исключения и `respond`, который получает каждый готовый ответ обработчика
вместе с исключением и запросом:

```php
->withExceptions(function (Exceptions $exceptions): void {
    $exceptions->dontReport([ProblemException::class]);

    $exceptions->render(fn (ProblemException $e, Request $request) => $e->problem->toResponse($request));

    $exceptions->respond(function (Response $response, Throwable $e, Request $request): Response {
        $status = $response->getStatusCode();

        if (! $request->is('api/*') || $status < 400 || ($status >= 500 && config('app.debug'))) {
            return $response;
        }

        if (str_contains((string) $response->headers->get('Content-Type'), 'problem+json')) {
            return $response;
        }

        $problem = (new Problem($status))->toResponse($request);

        foreach (['Retry-After', 'WWW-Authenticate', 'Allow', 'X-Request-Id'] as $name) {
            if ($response->headers->has($name)) {
                $problem->headers->set($name, $response->headers->get($name));
            }
        }

        return $problem;
    });
})
```

- `respond` заменяет любой ответ API с ошибкой, который ещё не в формате Problem Details, на `about:blank` с тем
  же кодом. Так исключения фреймворка (404 маршрута, 405, 419) не уходят в виде `{"message": "..."}`.
- Страховка срезает тело исходного ответа. Ошибки валидации и доменные ошибки должны быть отрисованы раньше,
  собственными `render`, — иначе клиент потеряет `errors`.
- Заголовки исходного ответа, которые клиенту нужны для реакции (`Retry-After` у 429, `Allow` у 405), переносятся.
- В режиме отладки ответы 5xx не трогаются, чтобы видеть стек локально.

## Как клиенту различать ошибки

Порядок разбора одинаков в любом языке:

1. Код HTTP определяет класс реакции: исправить запрос, авторизоваться, повторить позже.
2. Если тело — Problem Details, причину определяет `type`, сравниваемый как строка целиком.
3. Неизвестный `type` или `about:blank` — ветка по умолчанию по коду HTTP.
4. `title` и `detail` показывают пользователю или пишут в лог, но не разбирают.
5. Неизвестные поля игнорируют.

Клиент на Laravel HTTP-клиенте, обращающийся к соседнему сервису:

```php
$response = Http::acceptJson()->post($url.'/api/v1/carts/'.$cartId.'/checkout', $payload);

if ($response->successful()) {
    return CheckoutResult::fromArray($response->json());
}

$type = str_contains((string) $response->header('Content-Type'), 'problem+json')
    ? (string) $response->json('type', 'about:blank')
    : 'about:blank';

throw match ($type) {
    'https://api.example.kz/problems/offer-out-of-stock' => new OfferOutOfStock(
        offerId: (int) $response->json('offer_id'),
        available: (int) $response->json('available_quantity'),
    ),
    'https://api.example.kz/problems/validation-failed' => new RemoteValidationFailed($response->json('errors', [])),
    default => new RemoteServiceError($response->status(), (string) $response->json('title', $response->reason())),
};
```

То же на Go. `encoding/json` по умолчанию пропускает неизвестные поля, а отсутствующий `type` оставляет
предзаполненное `about:blank` — оба правила RFC выполняются сами собой:

```go
type FieldError struct {
	Pointer string `json:"pointer"`
	Code    string `json:"code"`
	Detail  string `json:"detail"`
}

type Problem struct {
	Type     string       `json:"type"`
	Title    string       `json:"title"`
	Status   int          `json:"status"`
	Detail   string       `json:"detail"`
	Instance string       `json:"instance"`
	Errors   []FieldError `json:"errors"`
}

func (p *Problem) Error() string {
	return fmt.Sprintf("%d %s: %s", p.Status, p.Title, p.Detail)
}

func decodeProblem(resp *http.Response) error {
	p := &Problem{Type: "about:blank", Status: resp.StatusCode}
	mediaType, _, _ := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	if mediaType == "application/problem+json" {
		if err := json.NewDecoder(resp.Body).Decode(p); err != nil {
			return fmt.Errorf("decode problem: %w", err)
		}
	}
	return p
}
```

Вызывающий код достаёт проблему через `errors.As(err, &p)` и сравнивает `p.Type` с константами.

## Подводные камни

- `type` формируется из текста исключения или имени класса — переименование класса ломает клиентов.
- `status` в теле расходится с кодом ответа: например, тело собрано для 422, а middleware поменял код на 400.
- В `detail` попадают текст исключения базы данных, путь к файлу, идентификаторы внутренних систем.
- Один тип на всё (`/problems/error`) — формат соблюдён, но клиенту снова приходится разбирать `detail`.
- Часть ошибок в Problem Details, часть — в формате фреймворка или веб-сервера. Ответы nginx и ingress (502, 504,
  413) приходят без JSON-тела, клиент должен это переживать.
- Ответы с ошибками не описаны в OpenAPI: схему Problem Details и перечень типов выносят в общие компоненты
  спецификации и подключают ко всем операциям ([документация API](../documentation/index.md)).

## См. также

- [Ошибки и валидация](../errors/index.md) — коды HTTP для доменных ошибок, `errors`, `request_id`, полный обработчик.
- [Idempotency Keys](../idempotency/index.md) — типы проблем `409` и `422` для ключей идемпотентности.
- [Rate Limiting](../rate-limiting/index.md) — ответ `429` и `Retry-After`.
- [Методы и коды состояния](../../http/methods-and-status-codes/index.md),
  [заголовки и согласование содержимого](../../http/headers-and-cookies/index.md)
- [Ошибки в Go](../../../languages/go/errors/index.md) — `errors.As` и собственные типы ошибок.

## Источники

- [RFC 9457: Problem Details for HTTP APIs](https://www.rfc-editor.org/rfc/rfc9457)
- [RFC 7807: Problem Details for HTTP APIs (obsoleted)](https://www.rfc-editor.org/rfc/rfc7807)
- [IANA: HTTP Problem Types](https://www.iana.org/assignments/http-problem-types/http-problem-types.xhtml)
- [RFC 6901: JSON Pointer](https://www.rfc-editor.org/rfc/rfc6901)
- [RFC 4151: The 'tag' URI Scheme](https://www.rfc-editor.org/rfc/rfc4151)
- [Laravel 13.x: Error Handling](https://laravel.com/docs/13.x/errors)
- [laravel/framework 13.x: Handler](https://github.com/laravel/framework/blob/13.x/src/Illuminate/Foundation/Exceptions/Handler.php)
- [laravel/framework 13.x: InteractsWithContentTypes](https://github.com/laravel/framework/blob/13.x/src/Illuminate/Http/Concerns/InteractsWithContentTypes.php)
- [Go: package encoding/json](https://pkg.go.dev/encoding/json), [package mime](https://pkg.go.dev/mime)
