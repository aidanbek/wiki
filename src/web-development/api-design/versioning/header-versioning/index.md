# Header Versioning

Версия передаётся в отдельном заголовке запроса: `API-Version: 2` или датой — `API-Version: 2026-11-01`. URL
ресурса остаётся одним для всех версий. Вариант `X-API-Version` встречается в старых API; префикс `X-` для новых
заголовков не рекомендован (RFC 6648). Общие правила совместимости и вывода версий — в
[общей странице о версионировании](../index.md).

## Механика

```http
GET /api/orders/1042 HTTP/1.1
Host: api.example.kz
API-Version: 2
```

```http
HTTP/1.1 200 OK
Content-Type: application/json
API-Version: 2
Vary: API-Version
```

- Сервер возвращает применённую версию в ответе: клиент видит, что его запрос обработан в ожидаемой версии, а не в
  версии по умолчанию.
- `Vary: API-Version` обязателен, если ответы кэшируются: без него кэш отдаст ответ одной версии клиенту другой.
- Неизвестная версия — ошибка 400 с перечнем поддерживаемых, а не тихий откат к умолчанию.

Главный вопрос — что делать с запросом без заголовка.

| Вариант | Поведение | Последствия |
| --- | --- | --- |
| Последняя версия | Запрос без заголовка идёт в новейшую | Выпуск новой версии ломает всех, кто забыл заголовок |
| Самая старая | Идёт в первую версию | Старую версию невозможно отключить |
| Закреплённая за клиентом | Версия хранится у ключа API и задаётся при его выпуске | Клиент обновляется явным действием; заголовок нужен для проверки |
| Отказ | 400, заголовок обязателен | Строго, но неудобно для ручных запросов |

Для API с ключами рабочий вариант — закрепление за клиентом: так устроены версии по датам у Stripe.

## Middleware в Laravel

Middleware определяет версию, проверяет её и кладёт в атрибуты запроса; контроллер выбирает ресурс по версии.

```php
<?php

declare(strict_types=1);

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;
use Symfony\Component\HttpKernel\Exception\BadRequestHttpException;

final class ResolveApiVersion
{
    private const SUPPORTED = ['1', '2'];

    public function handle(Request $request, Closure $next): Response
    {
        $version = $request->header('API-Version')
            ?? $request->user()?->currentAccessToken()?->api_version
            ?? throw new BadRequestHttpException('Заголовок API-Version обязателен.');

        if (! in_array($version, self::SUPPORTED, true)) {
            throw new BadRequestHttpException('Поддерживаемые версии: '.implode(', ', self::SUPPORTED).'.');
        }

        $request->attributes->set('api_version', $version);

        $response = $next($request);
        $response->headers->set('API-Version', $version);
        $response->headers->set('Vary', 'API-Version', false);

        return $response;
    }
}
```

```php
<?php

declare(strict_types=1);

namespace App\Http\Controllers\Api;

use App\Http\Resources\V1;
use App\Http\Resources\V2;
use App\Models\Order;
use Illuminate\Http\Request;
use Illuminate\Http\Resources\Json\JsonResource;

final class OrderController
{
    public function show(Request $request, Order $order): JsonResource
    {
        return match ($request->attributes->get('api_version')) {
            '1' => new V1\OrderResource($order),
            '2' => new V2\OrderResource($order),
        };
    }
}
```

Поле `api_version` у токена — собственная колонка приложения, в Sanctum её нет. Маршрут и контроллер одни, поэтому
различия версий сосредоточены в ресурсах и классах запросов. Когда версии расходятся в поведении, а не только в
форме ответа, ветвление расползается по коду — это сигнал перейти на раздельные маршруты.

## Ограничения

- Версию не видно в URL: в логах доступа и метриках её нужно добавлять отдельным полем, иначе не посчитать, кто
  остался на старой.
- Запрос нельзя воспроизвести одной ссылкой; в документации и примерах заголовок легко пропустить.
- Ingress маршрутизирует по заголовку сложнее, чем по пути.
- CORS: нестандартный заголовок запроса вызывает preflight и должен быть разрешён в `Access-Control-Allow-Headers`.

## Когда брать

Версий много и они мелкие (в том числе по датам); у каждого клиента есть ключ, к которому можно привязать версию;
URL ресурсов должны оставаться стабильными. Для API с редкими мажорными версиями проще
[версия в пути](../url-versioning/index.md).

## См. также

- [API Versioning](../index.md), [URL versioning](../url-versioning/index.md),
  [Content negotiation](../content-negotiation/index.md)
- [HTTP-кэширование](../../../../fundamentals/caching/system-level/http-caching/index.md) — `Vary`.

## Источники

- [RFC 6648: Deprecating the "X-" Prefix](https://www.rfc-editor.org/rfc/rfc6648)
- [RFC 9110: HTTP Semantics, Vary](https://www.rfc-editor.org/rfc/rfc9110#field.vary)
- [Stripe API: Versioning](https://docs.stripe.com/api/versioning)
