# Заголовки и cookie

Четыре группы заголовков, которые определяют поведение приложения за прокси: cookie (состояние поверх протокола
без состояния), согласование содержимого и `Vary`, сжатие, заголовки о исходном клиенте (`Forwarded`,
`X-Forwarded-*`). Заголовки кэширования разобраны в
[HTTP-кэшировании](../../../fundamentals/caching/system-level/http-caching/index.md).

Сверено с RFC 6265, RFC 7239, RFC 9110, документацией Laravel 13.x (Requests, `config/session.php`),
nginx (stable 1.30) и Traefik 3.8 (декабрь 2026). Атрибут `SameSite` и префиксы имён описаны в черновике
draft-ietf-httpbis-rfc6265bis-22, который на момент сверки не опубликован как RFC. Код на странице не запускался.

## Cookie

Сервер просит клиента сохранить пару «имя — значение» заголовком `Set-Cookie`; клиент возвращает подходящие
пары в заголовке `Cookie` каждого следующего запроса. Атрибуты обратно не отправляются — сервер видит только
имена и значения.

```http
HTTP/1.1 200 OK
Set-Cookie: __Host-session=eyJpdiI6Ik...; Path=/; Max-Age=7200; Secure; HttpOnly; SameSite=Lax
Set-Cookie: locale=ru; Path=/; Max-Age=31536000; Secure; SameSite=Lax
```

```http
GET /cart HTTP/1.1
Host: shop.example.com
Cookie: __Host-session=eyJpdiI6Ik...; locale=ru
```

| Атрибут | Что задаёт | Без атрибута |
|---|---|---|
| `Max-Age`, `Expires` | срок жизни; `Max-Age` приоритетнее | сессионная cookie, живёт до закрытия браузера |
| `Domain` | cookie отправляется на домен и все поддомены | только на точный хост, выставивший cookie |
| `Path` | префикс пути | каталог пути запроса |
| `Secure` | только по HTTPS | отправляется и по HTTP |
| `HttpOnly` | недоступна из `document.cookie` | доступна скриптам |
| `SameSite` | отправка при межсайтовых запросах | зависит от браузера (в Chrome — как `Lax`) |
| `Partitioned` | отдельное хранилище на каждый сайт верхнего уровня (CHIPS) | общее хранилище |

Что следует из таблицы:

- `Domain=example.com` расширяет область: cookie получат `shop.example.com`, `blog.example.com` и любой
  поддомен, включая сданный в чужие руки. Отсутствие `Domain` — более строгий вариант.
- `Path` — средство разделения, но не защиты: скрипт того же origin прочитает cookie другого пути через iframe.
- `SameSite=Strict` не отправляет cookie ни при каких межсайтовых запросах, включая переход по ссылке;
  `Lax` отправляет при навигации верхнего уровня безопасным методом; `None` отправляет всегда и требует
  `Secure`. Граница проходит по site (регистрируемый домен), а не по origin: поддомены — один site.
- Удаление — `Set-Cookie` с тем же именем, `Domain` и `Path` и `Max-Age=0`. При несовпадении `Path` или
  `Domain` создаётся вторая cookie с тем же именем, и сервер получает обе.
- Ограничения браузеров: около 4 КБ на cookie и десятки cookie на домен; Chrome ограничивает срок жизни
  400 днями. Cookie едут в каждом запросе, включая статику на том же хосте, поэтому в них держат идентификатор,
  а не данные.

Префиксы имён — проверка на стороне браузера, которую нельзя обойти с поддомена:

| Префикс | Браузер примет cookie, только если |
|---|---|
| `__Secure-` | есть `Secure`, установлена по HTTPS |
| `__Host-` | есть `Secure`, `Path=/`, нет `Domain`, установлена по HTTPS |

`__Host-` закрывает атаку подстановки: скомпрометированный поддомен не может выставить cookie с таким именем
на родительский домен и подменить сессию или CSRF-токен.

В Laravel атрибуты сессионной cookie задаются в `config/session.php`:

| Ключ | Переменная окружения | По умолчанию |
|---|---|---|
| `cookie` | `SESSION_COOKIE` | имя приложения + `-session` (в старых проектах — `_session`) |
| `path` | `SESSION_PATH` | `/` |
| `domain` | `SESSION_DOMAIN` | не задан |
| `secure` | `SESSION_SECURE_COOKIE` | не задан |
| `http_only` | `SESSION_HTTP_ONLY` | `true` |
| `same_site` | `SESSION_SAME_SITE` | `lax` |
| `partitioned` | `SESSION_PARTITIONED_COOKIE` | `false` |

`SESSION_SECURE_COOKIE=true` в production задают явно. За прокси, завершающим TLS, приложение без настроенных
доверенных прокси считает запрос пришедшим по HTTP — и флаг `Secure`, и схема в генерируемых ссылках зависят
от раздела [«Прокси-заголовки»](#Прокси-заголовки).

Сессии, CSRF и хранение токенов — в [Authentication](../../../security/application-security/authentication/index.md),
[CSRF](../../../security/application-security/csrf/index.md) и
[JWT](../../../security/application-security/jwt/index.md).

## Content negotiation

Клиент перечисляет предпочтения в заголовках `Accept*`, сервер выбирает представление и сообщает выбор в
`Content-*`.

| Запрос | Ответ | Что согласуется |
|---|---|---|
| `Accept` | `Content-Type` | формат |
| `Accept-Language` | `Content-Language` | язык |
| `Accept-Encoding` | `Content-Encoding` | сжатие |

```http
GET /api/v1/products/1042 HTTP/1.1
Host: api.example.com
Accept: application/json;q=1.0, application/xml;q=0.5, */*;q=0.1
Accept-Language: ru-KZ, ru;q=0.9, kk;q=0.8, en;q=0.5
```

```http
HTTP/1.1 200 OK
Content-Type: application/json
Content-Language: ru
Vary: Accept, Accept-Language
```

Параметр `q` — вес от 0 до 1, по умолчанию 1; `q=0` означает «не присылать».

| Код | Когда |
|---|---|
| `406 Not Acceptable` | ни одно представление не подходит под `Accept*`; сервер вправе вместо этого отдать формат по умолчанию |
| `415 Unsupported Media Type` | сервер не понимает `Content-Type` или `Content-Encoding` тела запроса |

`Accept` относится к ответу, `Content-Type` запроса — к телу запроса; на ревью их регулярно путают, проверяя
`Accept` там, где нужно отклонить тело неподдерживаемого формата кодом `415`. В ответе на `415` сервер
перечисляет допустимые форматы в `Accept` (для неподдерживаемого сжатия — в `Accept-Encoding`), для PATCH —
в `Accept-Patch` (RFC 5789).

В Laravel: `$request->accepts([...])`, `$request->prefers([...])`, `$request->getAcceptableContentTypes()`,
`$request->expectsJson()`. От `expectsJson()` зависит формат ошибок: клиент API без `Accept: application/json`
получит на ошибку валидации редирект `302` вместо `422`. Версионирование через `Accept` — в
[Content Negotiation Versioning](../../api-design/versioning/content-negotiation/index.md).

## Vary

`Vary` перечисляет заголовки запроса, от которых зависит выбранное представление. Кэш добавляет их значения
к ключу: ответ с `Vary: Accept-Language` для `ru` не будет отдан клиенту с `en`.

- Нет `Vary` при согласовании — общий кэш отдаст JSON тому, кто просил HTML, или русский текст
  англоязычному клиенту.
- `Vary: Cookie` и `Vary: User-Agent` дают почти уникальный ключ на каждого клиента и обнуляют hit ratio.
  Признак нормализуют на edge в заголовок с малым числом значений (`X-Device: mobile|desktop`) и варьируют
  по нему.
- `Vary: *` означает, что ответ нельзя переиспользовать без обращения к серверу.
- `Vary` должен быть и в `304`, и в ответах, где согласование выбрало вариант по умолчанию.

Нормализация и поведение nginx и CDN — в
[HTTP-кэшировании](../../../fundamentals/caching/system-level/http-caching/index.md).

## Сжатие

Клиент объявляет поддерживаемые кодировки в `Accept-Encoding`, сервер сжимает тело и указывает
`Content-Encoding`. Сжатое и несжатое представления — разные варианты, поэтому нужен `Vary: Accept-Encoding`.

| Кодировка | Спецификация | Где применяют |
|---|---|---|
| `gzip` | RFC 1952 | везде, вариант по умолчанию |
| `br` (Brotli) | RFC 7932 | статика, сжатая заранее; текст на edge |
| `zstd` | RFC 8878 | быстрое сжатие динамических ответов |

Сжатие делает ближайший к клиенту прокси, а не приложение. В nginx `gzip` по умолчанию выключен, а после
включения сжимает только `text/html`:

```nginx
gzip on;
gzip_types application/json application/problem+json text/css application/javascript image/svg+xml;
gzip_min_length 1024;
gzip_comp_level 5;
gzip_proxied any;
gzip_vary on;
```

| Директива nginx | По умолчанию | Замечание |
|---|---|---|
| `gzip_types` | `text/html` | JSON без явного указания не сжимается |
| `gzip_min_length` | 20 | сравнивается с `Content-Length`; мелкие ответы сжимать невыгодно |
| `gzip_comp_level` | 1 | выше 5–6 прирост мал, расход CPU заметен |
| `gzip_proxied` | `off` | запросы с заголовком `Via` (пришедшие через другой прокси) не сжимаются |
| `gzip_vary` | `off` | без него `Vary: Accept-Encoding` не добавляется |

В Traefik за это отвечает middleware `compress`: кодировки по умолчанию `gzip, br, zstd`, порог
`minResponseBodyBytes` — 1024 байта.

Что учитывать:

- Сжимать уже сжатое (JPEG, WebP, архивы, видео) бесполезно; типы перечисляют явно.
- Сжатие в двух местах цепочки подряд не происходит (второй прокси видит `Content-Encoding`), но `gzip_proxied`
  по умолчанию выключает сжатие на nginx, стоящем за другим прокси, — ответы уходят несжатыми, если первый
  прокси сам не сжимает.
- Сжатие на лету меняет байты ответа, и nginx ослабляет ETag до `W/"..."`. Для `If-None-Match` это безвредно,
  для `If-Match` — нет: см. [условные запросы](../methods-and-status-codes/index.md#Условные-запросы).
- BREACH: если ответ по HTTPS сжимается и содержит одновременно секрет (CSRF-токен) и отражённый ввод
  атакующего, длина ответа выдаёт секрет по байту. Защита — не отражать ввод рядом с секретом или маскировать
  токен случайной солью на каждый ответ.
- Потоковые ответы (SSE) сжатие буферизует; для них его отключают.
- Сжатое тело запроса (`Content-Encoding: gzip` у POST) сервер обязан либо распаковать, либо ответить `415`.
  Распаковка без ограничения размера — вектор отказа в обслуживании.

## Прокси-заголовки

После прокси, завершающего TLS, приложение видит TCP-соединение от прокси по HTTP. Адрес клиента, исходную
схему и хост прокси передаёт заголовками.

| Заголовок | Содержимое |
|---|---|
| `X-Forwarded-For` | список адресов: клиент, затем каждый прокси, дописавший предыдущий узел |
| `X-Forwarded-Proto` | схема исходного запроса: `http` или `https` |
| `X-Forwarded-Host`, `X-Forwarded-Port` | исходные хост и порт |
| `X-Real-IP` | один адрес; соглашение nginx, не стандарт |
| `Forwarded` | стандартная замена (RFC 7239): `for`, `proto`, `host`, `by` |

```http
GET /api/v1/orders HTTP/1.1
Host: api.example.com
X-Forwarded-For: 203.0.113.7, 198.51.100.20, 10.42.0.15
X-Forwarded-Proto: https
Forwarded: for=203.0.113.7;proto=https;host=api.example.com, for=198.51.100.20
```

Любой из этих заголовков клиент может прислать сам. Прокси дописывает адрес в конец списка, поэтому
достоверны только элементы, добавленные своими прокси. Алгоритм: идти по `X-Forwarded-For` справа налево,
пропуская адреса доверенных прокси; первый недоверенный адрес — клиент. Левый элемент списка — то, что
написал клиент.

Последствия ошибки в обе стороны:

- доверие ко всем источникам: клиент подставляет чужой IP и обходит rate limiting, списки разрешённых адресов
  и аудит, а `X-Forwarded-Host` даёт отравление ссылок сброса пароля;
- отсутствие доверия своим прокси: все запросы приходят с адреса балансировщика, лимит по IP срабатывает
  на всех пользователей сразу, `url()` генерирует `http://`, cookie теряют `Secure`.

Цепочка «WAF → Traefik → nginx → приложение» настраивается на каждом узле:

- **Traefik**: `entryPoints.<name>.forwardedHeaders.trustedIPs` — адреса WAF. От остальных источников
  `X-Forwarded-*` отбрасываются и заполняются заново; `forwardedHeaders.insecure` — только для тестов.
  Заголовок `Forwarded` Traefik не обрабатывает и пропускает как есть от любого клиента — его снимают
  middleware `headers` или не используют в приложении вовсе.
- **nginx**: дописывает узел через `$proxy_add_x_forwarded_for`; для логов и `limit_req` реальный адрес
  восстанавливает модуль realip.
- **Приложение**: список доверенных прокси и набор заголовков, которым оно верит.

```nginx
set_real_ip_from 10.42.0.0/16;
real_ip_header X-Forwarded-For;
real_ip_recursive on;

location / {
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_pass http://app;
}
```

Если TLS завершён выше nginx, `$scheme` здесь равен `http` и затирает верное значение; тогда пробрасывают
`$http_x_forwarded_proto`, предварительно убедившись, что вышестоящий узел его перезаписывает.

В Laravel middleware `TrustProxies` настраивается в `bootstrap/app.php`:

```php
->withMiddleware(function (Middleware $middleware): void {
    $middleware->trustProxies(
        at: ['10.42.0.0/16'],
        headers: Request::HEADER_X_FORWARDED_FOR
            | Request::HEADER_X_FORWARDED_HOST
            | Request::HEADER_X_FORWARDED_PORT
            | Request::HEADER_X_FORWARDED_PROTO,
    );
})
```

- `at` — адреса, с которых приложение принимает прокси-заголовки. `at: '*'` доверяет любому источнику и
  допустим, только когда приложение недостижимо в обход прокси (NetworkPolicy, закрытая сеть).
- `headers` — каким заголовкам верить. Для стандартного `Forwarded` — `Request::HEADER_FORWARDED`. Одновременно
  доверять `Forwarded` и `X-Forwarded-*` нельзя, если прокси перезаписывает только один из них: второй
  останется под контролем клиента.
- После настройки `$request->ip()`, `$request->isSecure()`, `$request->getHost()` и `url()` возвращают
  значения исходного запроса. Ограничение допустимых хостов — `$middleware->trustHosts(...)`.

В Kubernetes адрес клиента теряется ещё до HTTP: при `externalTrafficPolicy: Cluster` kube-proxy подменяет
адрес источника. Сохраняют его `externalTrafficPolicy: Local` либо PROXY protocol между балансировщиком и
ingress (в Traefik — `proxyProtocol.trustedIPs` на entrypoint).

## См. также

- [HTTP](../index.md), [методы и коды состояния](../methods-and-status-codes/index.md).
- [HTTP-кэширование](../../../fundamentals/caching/system-level/http-caching/index.md).
- [Traefik](../../../infrastructure/web-servers/traefik/index.md),
  [nginx](../../../infrastructure/web-servers/nginx/index.md).
- [CSRF](../../../security/application-security/csrf/index.md),
  [CORS](../../../security/application-security/cors/index.md),
  [XSS](../../../security/application-security/xss/index.md),
  [Security Headers](../../../security/security-headers/index.md).
- [Rate Limiting](../../api-design/rate-limiting/index.md) — где IP клиента становится ключом лимита.

## Источники

- [RFC 6265: HTTP State Management Mechanism](https://www.rfc-editor.org/rfc/rfc6265.html)
- [draft-ietf-httpbis-rfc6265bis: Cookies](https://datatracker.ietf.org/doc/draft-ietf-httpbis-rfc6265bis/) —
  `SameSite`, префиксы `__Host-` и `__Secure-`
- [RFC 9110: HTTP Semantics — Content Negotiation](https://www.rfc-editor.org/rfc/rfc9110.html#name-content-negotiation)
- [RFC 7239: Forwarded HTTP Extension](https://www.rfc-editor.org/rfc/rfc7239.html)
- [Laravel 13.x: HTTP Requests — Configuring Trusted Proxies](https://laravel.com/docs/13.x/requests#configuring-trusted-proxies)
- [laravel/framework: config/session.php](https://github.com/laravel/framework/blob/13.x/config/session.php)
- [nginx: ngx_http_gzip_module](https://nginx.org/en/docs/http/ngx_http_gzip_module.html)
- [nginx: ngx_http_realip_module](https://nginx.org/en/docs/http/ngx_http_realip_module.html)
- [Traefik 3.8: EntryPoints — Forwarded Headers](https://doc.traefik.io/traefik/reference/install-configuration/entrypoints/)
- [Traefik 3.8: Compress middleware](https://doc.traefik.io/traefik/reference/routing-configuration/http/middlewares/compress/)
- [MDN: Set-Cookie](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Set-Cookie)
