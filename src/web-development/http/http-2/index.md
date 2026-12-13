# HTTP/2

Бинарный формат передачи той же семантики HTTP поверх одного TCP-соединения (RFC 9113, заменил RFC 7540).
Методы, коды и заголовки не меняются; меняется то, как сообщения делятся на фреймы и как несколько запросов
делят одно соединение. Задача — убрать очередь запросов HTTP/1.1 и стоимость повторяющихся заголовков.

Сверено с RFC 9113, документацией nginx (stable 1.30, mainline 1.31), Traefik 3.8 и Laravel Octane 2.x
(декабрь 2026). Код на странице не запускался.

## Устройство

| Понятие | Что это |
|---|---|
| соединение | одно TCP-соединение с TLS, ALPN-идентификатор `h2` |
| поток (stream) | один обмен «запрос — ответ»; номера потоков клиента нечётные |
| фрейм | единица передачи: `HEADERS`, `DATA`, `SETTINGS`, `WINDOW_UPDATE`, `RST_STREAM`, `GOAWAY`, `PING` |
| HPACK | сжатие заголовков: статическая таблица, динамическая таблица на соединение, Huffman (RFC 7541) |
| flow control | окно на поток и на соединение; получатель расширяет его фреймом `WINDOW_UPDATE` |

Фреймы разных потоков чередуются в соединении произвольно, поэтому медленный ответ не задерживает остальные.
Стартовой строки нет, её заменяют псевдозаголовки:

```http
:method: GET
:scheme: https
:authority: api.example.com
:path: /api/v1/products?brand=bosch
accept: application/json
```

```http
:status: 200
content-type: application/json
etag: "7"
```

Отличия от HTTP/1.1, заметные приложению и конфигурации:

- имена заголовков только в нижнем регистре; `Host` заменён на `:authority`;
- заголовки уровня соединения запрещены: `Connection`, `Keep-Alive`, `Transfer-Encoding`, `Upgrade`. Прокси
  обязан убрать их при переводе запроса из HTTP/1.1;
- текстовой фразы у кода состояния нет;
- `chunked` не нужен: тело идёт фреймами `DATA`, конец потока отмечает флаг `END_STREAM`;
- WebSocket работает через расширенный `CONNECT` (RFC 8441), а не через `Upgrade`;
- одно соединение может обслуживать несколько хостов, если сертификат покрывает их и они разрешаются в тот же
  адрес (connection coalescing). Сервер, не обслуживающий запрошенный хост, отвечает `421 Misdirected Request`.

## Что осталось и что отменено

- **Head-of-line blocking на уровне TCP.** TCP доставляет байты строго по порядку. Потерянный сегмент
  останавливает выдачу данных всех потоков, пока не придёт повтор. На канале с потерями в 1–2 % одно
  соединение HTTP/2 может оказаться медленнее шести соединений HTTP/1.1, где потеря задевает только одно.
  Устраняет это только [HTTP/3](../http-3/index.md).
- **Server push** не используется: Chrome отключил его в версии 106, в nginx директивы `http2_push`,
  `http2_push_preload` и `http2_max_concurrent_pushes` объявлены устаревшими в 1.25.1. Замена — ответ
  `103 Early Hints` с `Link: </app.css>; rel=preload`. Его отправляет приложение; nginx с 1.29.0 передаёт
  такой ответ от upstream клиенту, если условие в директиве `early_hints` истинно.
- **Приоритеты потоков** из RFC 7540 (дерево зависимостей) объявлены устаревшими в RFC 9113. Замена —
  заголовок `Priority` и фрейм `PRIORITY_UPDATE` (RFC 9218).

## Эксплуатация

Лимит одновременных потоков сервер объявляет параметром `SETTINGS_MAX_CONCURRENT_STREAMS`.

| | nginx | Traefik |
|---|---|---|
| включение | `http2 on;` (директива с 1.25.1; параметр `listen ... http2` устарел) | включён на TLS-entrypoint |
| лимит потоков | `http2_max_concurrent_streams`, по умолчанию 128 | `http2.maxConcurrentStreams`, по умолчанию 250 |
| срок жизни соединения | `keepalive_requests`, `keepalive_time`, `keepalive_timeout` | `transport.keepAliveMaxRequests`, `keepAliveMaxTime` (по умолчанию без лимита) |
| HTTP/2 к бэкенду | `proxy_http_version 2;` (с 1.29.4) | по HTTPS включён; `serversTransport.disableHTTP2` выключает |

```nginx
server {
    listen 443 ssl;
    http2 on;

    ssl_certificate     /etc/nginx/tls/example.crt;
    ssl_certificate_key /etc/nginx/tls/example.key;

    location / {
        proxy_pass http://app;
    }
}
```

Что учитывать:

- **Балансировка.** Клиент держит одно долгоживущее соединение, и L4-балансировщик привязывает все его
  запросы к одному узлу. Для gRPC между сервисами в Kubernetes это означает, что `Service` типа ClusterIP
  не распределяет запросы: нужен L7-прокси, headless-сервис с балансировкой на клиенте или service mesh.
- **Выкатка.** Сервер завершает соединение фреймом `GOAWAY` с номером последнего принятого потока; клиент
  доводит начатые потоки и открывает новое соединение. Ограничение срока жизни соединения нужно, чтобы после
  добавления узлов нагрузка перераспределялась.
- **Атаки на мультиплексирование.** Rapid Reset (CVE-2023-44487): клиент открывает поток и сразу шлёт
  `RST_STREAM`, не упираясь в лимит одновременных потоков, а сервер успевает начать работу над каждым
  запросом. Лечится обновлением сервера и лимитами на частоту сбросов; лимит потоков сам по себе не защищает.
- **Отладка.** `curl -v --http2`, `nghttp -nv`; в логе nginx переменная `$http2` принимает значения `h2`, `h2c`
  или пустую строку.
- **Где выигрыш.** Много мелких запросов к одному origin: страница с десятками ресурсов, клиент API с
  параллельными вызовами. Для одной большой загрузки разницы с HTTP/1.1 нет.

## Между прокси и приложением

HTTP/2 решает три проблемы: лимит соединений браузера, стоимость установки TLS-соединения и размер
повторяющихся заголовков на медленном канале. Между edge-прокси и приложением в одном кластере ни одна из них
не стоит:

| Проблема | Браузер → edge | Прокси → приложение |
|---|---|---|
| лимит параллельных соединений | шесть на origin | пул keep-alive-соединений любого размера |
| стоимость нового соединения | TCP + TLS через интернет | локальная сеть, часто без TLS, соединения переиспользуются |
| размер заголовков | заметен на мобильной сети | пренебрежим |
| потери пакетов | есть | практически нет |

Отдельно по вариантам запуска PHP:

- **PHP-FPM** говорит по FastCGI, а не по HTTP: `fastcgi_pass`, один запрос на соединение с воркером
  (`fastcgi_keep_conn on` оставляет соединение открытым). Версия HTTP заканчивается на nginx.
- **Octane** (FrankenPHP, RoadRunner, Swoole) принимает HTTP. Документация Laravel рекомендует в production
  ставить перед ним nginx или другой веб-сервер для статики и TLS. Число одновременно обрабатываемых запросов
  равно числу воркеров, поэтому мультиплексирование сотен потоков в одном соединении ничего не ускоряет:
  запросы всё равно ждут свободного воркера. Достаточно HTTP/1.1 с keep-alive к upstream.
- FrankenPHP умеет сам отдавать HTTP/2 и HTTP/3 наружу (`octane:start --https`); это вариант «без отдельного
  прокси», а не способ ускорить связку с прокси.

Когда HTTP/2 до бэкенда нужен:

- gRPC — работает только поверх HTTP/2 (в nginx — `grpc_pass`);
- двунаправленные и долгие потоки, которых много на одно соединение;
- требование сквозного TLS с малым числом соединений между дата-центрами.

Побочные эффекты включения без необходимости: лимит потоков на стороне бэкенда становится ещё одним узким
местом, балансировка превращается из «по запросам» в «по соединениям», а отладка обмена усложняется.

## См. также

- [HTTP](../index.md) — keep-alive, ALPN, сравнение версий.
- [HTTP/3 (QUIC)](../http-3/index.md).
- [gRPC](../../grpc/index.md).
- [nginx](../../../infrastructure/web-servers/nginx/index.md),
  [Traefik](../../../infrastructure/web-servers/traefik/index.md),
  [Load Balancers](../../../infrastructure/networking/load-balancers/index.md).
- [Laravel Octane](../../../languages/php/laravel/octane/index.md).

## Источники

- [RFC 9113: HTTP/2](https://www.rfc-editor.org/rfc/rfc9113.html)
- [RFC 7541: HPACK](https://www.rfc-editor.org/rfc/rfc7541.html)
- [RFC 9218: Extensible Prioritization Scheme for HTTP](https://www.rfc-editor.org/rfc/rfc9218.html)
- [RFC 8441: Bootstrapping WebSockets with HTTP/2](https://www.rfc-editor.org/rfc/rfc8441.html)
- [RFC 8297: An HTTP Status Code for Indicating Hints](https://www.rfc-editor.org/rfc/rfc8297.html)
- [nginx: ngx_http_v2_module](https://nginx.org/en/docs/http/ngx_http_v2_module.html)
- [nginx: ngx_http_proxy_module — proxy_http_version](https://nginx.org/en/docs/http/ngx_http_proxy_module.html#proxy_http_version)
- [Traefik 3.8: EntryPoints](https://doc.traefik.io/traefik/reference/install-configuration/entrypoints/)
- [Traefik 3.8: ServersTransport](https://doc.traefik.io/traefik/reference/routing-configuration/http/load-balancing/serverstransport/)
- [Laravel 13.x: Octane — Serving Your Application via Nginx](https://laravel.com/docs/13.x/octane#serving-your-application-via-nginx)
- [Chrome for Developers: Remove HTTP/2 Server Push from Chrome](https://developer.chrome.com/blog/removing-push)
- [CVE-2023-44487: HTTP/2 Rapid Reset](https://nvd.nist.gov/vuln/detail/CVE-2023-44487)
