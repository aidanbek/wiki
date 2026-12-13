# HTTP

HyperText Transfer Protocol — протокол прикладного уровня без состояния: клиент шлёт запрос, сервер отвечает.
С 2022 года спецификация разделена на семантику, общую для всех версий (методы, коды, заголовки — RFC 9110),
кэширование (RFC 9111) и три формата передачи: HTTP/1.1 (RFC 9112), HTTP/2 (RFC 9113), HTTP/3 (RFC 9114).
Приложение на PHP или Go работает с семантикой; версию протокола выбирают клиент и ближайший к нему прокси.

Сверено с RFC 9110, 9112, 7301, документацией nginx (stable 1.30, mainline 1.31) и Traefik 3.8
(декабрь 2026). Код на странице не запускался.

## Разделы

- [Методы и коды состояния](methods-and-status-codes/index.md) — safe / idempotent / cacheable, спорные коды
  (401/403, 400/422, 409, 412/428, редиректы, 202, 204, 429/503), условные запросы и `If-Match`.
- [Заголовки и cookie](headers-and-cookies/index.md) — cookie как механизм HTTP, content negotiation, `Vary`,
  сжатие, `Forwarded` / `X-Forwarded-*` и доверие к ним, Laravel `TrustProxies`.
- [HTTP/2](http-2/index.md) — потоки в одном TCP-соединении, HPACK, где он нужен и где нет.
- [HTTP/3 (QUIC)](http-3/index.md) — транспорт поверх UDP, 0-RTT и риск повторов, миграция соединений.

## Анатомия обмена

Запрос HTTP/1.1 — текст: стартовая строка, заголовки, пустая строка, тело.

```http
POST /api/v1/orders HTTP/1.1
Host: api.example.com
Authorization: Bearer eyJhbGciOi...
Content-Type: application/json
Accept: application/json
Content-Length: 52

{"items":[{"sku":"BRK-1042","quantity":2}],"city":1}
```

```http
HTTP/1.1 201 Created
Date: Sun, 13 Dec 2026 09:15:02 GMT
Content-Type: application/json
Content-Length: 63
Location: /api/v1/orders/8841
ETag: "1"
Cache-Control: no-store

{"id":8841,"status":"new","total":{"amount":46000,"cur":"KZT"}}
```

Что из этого обязательно и что часто путают:

- `Host` обязателен в HTTP/1.1; запрос без него сервер отклоняет кодом `400`. В HTTP/2 и HTTP/3 его роль
  играет псевдозаголовок `:authority`.
- Имена заголовков регистронезависимы. В HTTP/2 и HTTP/3 они передаются в нижнем регистре, поэтому код, который
  ищет `X-Request-Id` точным сравнением строки, ломается за прокси с HTTP/2.
- Длину тела задаёт `Content-Length` либо `Transfer-Encoding: chunked` (только HTTP/1.1). Оба сразу в одном
  сообщении — признак request smuggling: фронтенд и бэкенд по-разному определяют границу запроса. Прокси
  должен такие запросы отклонять или нормализовать.
- У ответов на `HEAD`, а также у `1xx`, `204` и `304` тела нет, даже если указан `Content-Length`.
- Текстовая фраза после кода (`Created`) не несёт смысла; в HTTP/2 и HTTP/3 её нет вовсе.

Тот же запрос в HTTP/2 и HTTP/3 передаётся бинарными фреймами, стартовую строку заменяют псевдозаголовки:

```http
:method: POST
:scheme: https
:authority: api.example.com
:path: /api/v1/orders
authorization: Bearer eyJhbGciOi...
content-type: application/json
accept: application/json
```

Посмотреть обмен целиком: `curl -v` (заголовки), `curl --http1.1`, `--http2`, `--http3` (выбор версии),
`curl -w '%{http_version}\n'` (какая версия согласована).

## Версии и выбор между ними

| | HTTP/1.1 | HTTP/2 | HTTP/3 |
|---|---|---|---|
| транспорт | TCP | TCP | QUIC поверх UDP |
| формат | текст | бинарные фреймы | бинарные фреймы |
| параллельные запросы | по одному на соединение | потоки в одном соединении | потоки в одном соединении |
| сжатие заголовков | нет | HPACK | QPACK |
| шифрование | необязательно | в браузерах только TLS | всегда TLS 1.3 |
| блокировка при потере пакета | одно соединение | все потоки соединения | только затронутый поток |
| установка соединения | TCP + TLS | TCP + TLS | совмещена, 1-RTT; 0-RTT при возобновлении |

Практическое правило для связки «браузер → edge → приложение»:

- на внешней границе (CDN, WAF, Traefik, nginx) включают HTTP/2 и HTTP/3: выигрыш дают плохие сети и
  страницы с десятками ресурсов;
- между прокси и приложением оставляют HTTP/1.1 с keep-alive (или FastCGI для PHP-FPM): сеть без потерь,
  соединений из пула хватает. Исключения — gRPC и долгие двунаправленные потоки,
  см. [HTTP/2](http-2/index.md#между-прокси-и-приложением);
- server push из HTTP/2 мёртв: Chrome выключил его в версии 106, nginx объявил директивы `http2_push*`
  устаревшими в 1.25.1. Замена — `103 Early Hints` с `Link: rel=preload`: его формирует приложение, а nginx
  с версии 1.29.0 пропускает клиенту по условию директивы `early_hints`.

## Соединения: keep-alive и head-of-line blocking

В HTTP/1.1 соединение по умолчанию постоянное: после ответа оно остаётся открытым для следующего запроса,
закрытие объявляется заголовком `Connection: close`. Запросы в соединении идут строго по очереди — пока не
получен ответ на первый, второй ждёт. Это head-of-line blocking на уровне приложения. Конвейерная отправка
(pipelining) проблему не сняла и в браузерах выключена; вместо неё браузер открывает до шести соединений на
origin, а серверный клиент держит пул.

HTTP/2 убрал очередь на уровне HTTP, но оставил её на уровне TCP: потерянный сегмент задерживает доставку
всех потоков соединения, пока не придёт повтор. HTTP/3 переносит потоки в транспорт, и потеря задерживает
только свой поток. Отсюда цепочка «1.1 → 2 → 3».

Настройки, от которых зависит поведение под нагрузкой:

| Где | Параметр | По умолчанию |
|---|---|---|
| nginx, клиентская сторона | `keepalive_timeout` | 75 секунд |
| | `keepalive_requests` | 1000 запросов на соединение |
| | `keepalive_time` | 1 час |
| nginx, к upstream | `proxy_http_version` | `1.1` с версии 1.29.7 (раньше `1.0`) |
| | `keepalive` в блоке `upstream` | `32 local` с 1.29.7 (раньше выключено) |
| Traefik, entrypoint | `transport.respondingTimeouts.idleTimeout` | 180 секунд |
| Traefik, к бэкенду | `forwardingTimeouts.idleConnTimeout` | 90 секунд |

Типичные ошибки:

- nginx старше 1.29.7 без `proxy_http_version 1.1`, `proxy_set_header Connection ""` и `keepalive` в `upstream`
  открывает новое TCP-соединение на каждый запрос. Под нагрузкой это исчерпание локальных портов и лишний
  TLS-handshake, если upstream по HTTPS.
- Таймаут простоя у бэкенда короче, чем у прокси. Бэкенд закрывает соединение в тот момент, когда прокси
  отправляет в него запрос; клиент получает `502`. Правило: таймаут простоя на принимающей стороне длиннее,
  чем на отправляющей, на каждом переходе цепочки.
- Повтор запроса после обрыва keep-alive-соединения безопасен только для идемпотентных методов. nginx по
  умолчанию не передаёт следующему серверу неидемпотентные запросы (`proxy_next_upstream` без `non_idempotent`).
- За L4-балансировщиком долгоживущие соединения распределяют нагрузку неравномерно: балансируются соединения,
  а не запросы. `keepalive_requests` и `keepalive_time` ограничивают срок жизни соединения и выравнивают
  распределение после выкатки.

## TLS и ALPN

Версия HTTP поверх TLS выбирается расширением ALPN (RFC 7301): клиент в ClientHello перечисляет протоколы,
сервер в ответе выбирает один. Идентификаторы: `http/1.1`, `h2`, `h3`. Лишнего обмена нет — выбор происходит
внутри TLS-handshake.

```shell
openssl s_client -connect api.example.com:443 -alpn h2,http/1.1 </dev/null 2>/dev/null | grep ALPN
```

- HTTP/3 через ALPN поверх TCP согласовать нельзя: это другой транспорт. Клиент узнаёт о нём из заголовка
  `Alt-Svc: h3=":443"; ma=86400` в ответе по HTTP/1.1 или HTTP/2 либо из DNS-записи типа HTTPS (RFC 9460).
- HTTP/2 без TLS (h2c) браузеры не поддерживают; он встречается только между сервисами, например для gRPC.
- В nginx `ssl_protocols` по умолчанию — `TLSv1.2 TLSv1.3`; согласованный протокол доступен в переменной
  `$ssl_alpn_protocol` и пригоден для лога доступа.
- TLS обычно завершается на edge-прокси. Приложение узнаёт о схеме исходного запроса только из
  `X-Forwarded-Proto` — см. [прокси-заголовки](headers-and-cookies/index.md#прокси-заголовки).

Сертификаты, версии TLS и наборы шифров — в [TLS/SSL](../../security/certificates/tls-ssl/index.md).

## Кэширование: выжимка

Подробно — в [HTTP-кэшировании](../../fundamentals/caching/system-level/http-caching/index.md). Минимум,
который нужен при проектировании эндпоинта:

- ответ `200` на GET без `Cache-Control` кэшировать разрешено (эвристика); персональные ответы помечаются
  `private` или `no-store` явно;
- `no-cache` означает «хранить можно, перед использованием проверить», запрет хранения — `no-store`;
- `max-age` — для браузера, `s-maxage` — для общих кэшей (CDN, reverse proxy);
- проверка свежести идёт условным запросом с `If-None-Match` и ответом `304`;
- всё, от чего зависит представление, перечисляется в `Vary`, иначе общий кэш отдаст чужой вариант.

## См. также

- [REST](../rest/index.md), [проектирование ресурсов](../rest/resource-design/index.md).
- [API Design](../api-design/index.md): [идемпотентность](../api-design/idempotency/index.md),
  [rate limiting](../api-design/rate-limiting/index.md),
  [Problem Details](../api-design/problem-details/index.md).
- [Traefik](../../infrastructure/web-servers/traefik/index.md),
  [nginx](../../infrastructure/web-servers/nginx/index.md),
  [TCP/IP](../../infrastructure/networking/tcp-ip/index.md).
- [Laravel Octane](../../languages/php/laravel/octane/index.md).
- [Application Security](../../security/application-security/index.md),
  [Security Headers](../../security/security-headers/index.md).

## Источники

- [RFC 9110: HTTP Semantics](https://www.rfc-editor.org/rfc/rfc9110.html)
- [RFC 9111: HTTP Caching](https://www.rfc-editor.org/rfc/rfc9111.html)
- [RFC 9112: HTTP/1.1](https://www.rfc-editor.org/rfc/rfc9112.html)
- [RFC 9113: HTTP/2](https://www.rfc-editor.org/rfc/rfc9113.html)
- [RFC 9114: HTTP/3](https://www.rfc-editor.org/rfc/rfc9114.html)
- [RFC 7301: TLS Application-Layer Protocol Negotiation Extension](https://www.rfc-editor.org/rfc/rfc7301.html)
- [RFC 9460: Service Binding and Parameter Specification via the DNS (SVCB and HTTPS)](https://www.rfc-editor.org/rfc/rfc9460.html)
- [nginx: ngx_http_core_module](https://nginx.org/en/docs/http/ngx_http_core_module.html) — `keepalive_*`,
  `early_hints`
- [nginx: ngx_http_upstream_module — keepalive](https://nginx.org/en/docs/http/ngx_http_upstream_module.html#keepalive)
- [nginx: ngx_http_proxy_module — proxy_http_version](https://nginx.org/en/docs/http/ngx_http_proxy_module.html#proxy_http_version)
- [Traefik 3.8: EntryPoints](https://doc.traefik.io/traefik/reference/install-configuration/entrypoints/)
- [Chrome for Developers: Remove HTTP/2 Server Push from Chrome](https://developer.chrome.com/blog/removing-push)
