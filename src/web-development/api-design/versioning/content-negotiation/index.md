# Content Negotiation Versioning

Версия — часть типа содержимого, который клиент запрашивает в `Accept`: `application/vnd.example.v2+json`.
Версионируется представление ресурса, а не API: URL один, клиент выбирает формат штатным механизмом согласования
содержимого HTTP. Общие правила совместимости — в [общей странице о версионировании](../index.md).

## Механика

Вендорный тип строится по схеме `application/vnd.<компания>.<версия>+json`; суффикс `+json` сообщает, что тело
разбирается как JSON.

```http
GET /api/orders/1042 HTTP/1.1
Host: api.example.kz
Accept: application/vnd.example.v2+json
```

```http
HTTP/1.1 200 OK
Content-Type: application/vnd.example.v2+json
Vary: Accept
```

Для запросов с телом версия формата тела передаётся в `Content-Type`:

```http
POST /api/orders HTTP/1.1
Content-Type: application/vnd.example.v2+json
Accept: application/vnd.example.v2+json
```

- Сервер не может отдать запрошенный тип — `406 Not Acceptable`; не понимает тип тела запроса —
  `415 Unsupported Media Type`.
- `Accept: application/json` или `*/*` без версии требует того же решения, что и запрос без заголовка версии:
  закреплённая за клиентом версия либо отказ.
- `Vary: Accept` обязателен для кэшируемых ответов. Значения `Accept` у клиентов разнообразны (списки типов,
  веса `q`), поэтому кэш дробится сильнее, чем при отдельном заголовке версии.
- Ошибки отдаются как `application/problem+json` независимо от запрошенной версии.

Вариант с параметром типа — `Accept: application/json; version=2` — проще на вид, но параметры у
`application/json` не определены, и часть библиотек их отбрасывает.

## Разбор в Laravel

```php
<?php

declare(strict_types=1);

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;
use Symfony\Component\HttpKernel\Exception\NotAcceptableHttpException;

final class NegotiateApiVersion
{
    private const TYPES = [
        'application/vnd.example.v1+json' => '1',
        'application/vnd.example.v2+json' => '2',
    ];

    public function handle(Request $request, Closure $next): Response
    {
        $type = $request->prefers(array_keys(self::TYPES))
            ?? throw new NotAcceptableHttpException('Поддерживаемые типы: '.implode(', ', array_keys(self::TYPES)));

        $request->attributes->set('api_version', self::TYPES[$type]);

        $response = $next($request);

        if ($response->isSuccessful()) {
            $response->headers->set('Content-Type', $type);
        }

        $response->headers->set('Vary', 'Accept', false);

        return $response;
    }
}
```

`$request->prefers()` учитывает веса `q` и возвращает первый подходящий тип из переданного списка либо `null`.
Запрос с `Accept: */*` подойдёт под первый тип списка — порядок в `TYPES` определяет версию по умолчанию; если
умолчание недопустимо, такой запрос отклоняют отдельной проверкой. Дальше версия используется так же, как в
[версионировании заголовком](../header-versioning/index.md).

## Ограничения

- Самый высокий порог для клиентов: в браузере и в `curl` без флагов запрос не воспроизвести, генераторы SDK и
  часть HTTP-клиентов подставляют собственный `Accept`.
- В OpenAPI каждая версия — отдельный ключ в `content` у каждого ответа; спецификация разрастается.
- В логах и метриках версию нужно выделять разбором `Accept`.
- Версия по смыслу относится к отдельному представлению, и появляется соблазн версионировать каждый ресурс
  независимо; клиенту приходится помнить таблицу «ресурс — версия».

## Когда брать

Гипермедийные API с собственными типами содержимого, где версия формата — естественная часть типа; API, где у
одного ресурса действительно несколько представлений. Так устроен, например, REST API GitHub: тип
`application/vnd.github+json`, при этом версия самого API передаётся отдельным заголовком с датой. Для типичного
JSON API маркетплейса способ даёт мало сверх [заголовка версии](../header-versioning/index.md) и стоит дороже.

## См. также

- [API Versioning](../index.md), [URL versioning](../url-versioning/index.md),
  [Header versioning](../header-versioning/index.md)
- [HTTP](../../../http/index.md) — согласование содержимого, коды 406 и 415.
- [HTTP-кэширование](../../../../fundamentals/caching/system-level/http-caching/index.md) — `Vary`.

## Источники

- [RFC 9110: HTTP Semantics, Content Negotiation](https://www.rfc-editor.org/rfc/rfc9110#name-content-negotiation)
- [RFC 6838: Media Type Specifications and Registration Procedures](https://www.rfc-editor.org/rfc/rfc6838) —
  вендорное дерево `vnd.` и структурные суффиксы
- [Laravel 13.x: Requests — Content Negotiation](https://laravel.com/docs/13.x/requests#content-negotiation)
