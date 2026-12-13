# HTTP/3 (QUIC)

Третий формат передачи HTTP (RFC 9114). Семантика та же, что в HTTP/1.1 и HTTP/2; транспорт — QUIC
(RFC 9000) поверх UDP, с собственными потоками, надёжной доставкой, контролем перегрузки и встроенным TLS 1.3.
Причина появления — head-of-line blocking в TCP, оставшийся в [HTTP/2](../http-2/index.md), и стоимость
установки соединения на мобильных сетях.

Сверено с RFC 9000, RFC 9001, RFC 9114, RFC 8470, документацией nginx (stable 1.30, mainline 1.31) и
Traefik 3.8 (декабрь 2026). Код на странице не запускался.

## Что меняет QUIC

| | TCP + TLS + HTTP/2 | QUIC + HTTP/3 |
|---|---|---|
| потоки | на уровне HTTP, поверх одного упорядоченного потока байтов | на уровне транспорта, порядок только внутри потока |
| потеря пакета | задерживает все потоки | задерживает потоки, чьи данные были в пакете |
| новое соединение | TCP-handshake, затем TLS: 2 RTT с TLS 1.3 | 1 RTT: транспорт и TLS совмещены |
| возобновление | 1 RTT + TLS 0-RTT | 0 RTT |
| идентификация соединения | адреса и порты обеих сторон | connection ID |
| шифрование | полезная нагрузка | полезная нагрузка и большая часть заголовков транспорта |
| реализация | ядро ОС | библиотека в пространстве пользователя |
| сжатие заголовков | HPACK | QPACK (RFC 9204) |

HPACK требует строгого порядка фреймов заголовков, которого QUIC не даёт, поэтому в HTTP/3 используется
QPACK: обновления динамической таблицы идут отдельным потоком. Поток, ссылающийся на ещё не полученную запись
таблицы, ждёт её — небольшой остаток head-of-line blocking, ограниченный настройкой числа блокируемых потоков.

## Обнаружение

Клиент не знает заранее, что сервер принимает QUIC. Первое соединение идёт по TCP, сервер объявляет HTTP/3
заголовком:

```http
HTTP/2 200
alt-svc: h3=":443"; ma=86400
```

Браузер запоминает это на `ma` секунд и следующие соединения пробует по QUIC, одновременно держа запасной
вариант по TCP. Второй способ — DNS-запись типа HTTPS с параметром `alpn="h3"` (RFC 9460): она позволяет
начать с QUIC уже первым соединением. UDP на порту 443 закрыт в части корпоративных сетей, поэтому HTTP/2 на
том же хосте обязателен как запасной путь.

## 0-RTT и повторы

При возобновлении соединения клиент отправляет запрос в первом же пакете, зашифровав его ключом из прошлой
сессии (early data). Сервер отвечает, не дожидаясь завершения handshake.

Плата — отсутствие защиты от повторов. Пакет с early data можно перехватить и отправить ещё раз: сервер,
особенно кластер из нескольких узлов, примет его повторно. Для `GET /products` это безвредно, для
`POST /payments` означает второе списание. У early data также нет forward secrecy относительно ключа сессии.

Правила:

- в early data допустимы только безопасные методы без побочных эффектов; браузеры так и поступают, но
  сторонний клиент или атакующий не обязан;
- TLS-терминатор передаёт признак дальше заголовком `Early-Data: 1` (RFC 8470);
- приложение или прокси, не готовое обработать такой запрос, отвечает `425 Too Early`; клиент повторяет запрос
  после завершения handshake;
- защитой от повторов служит идемпотентность самой операции, см.
  [Idempotency Keys](../../api-design/idempotency/index.md).

В nginx early data выключены по умолчанию (`ssl_early_data off`). Если их включают, признак пробрасывают
бэкенду и отсекают небезопасные методы:

```nginx
ssl_early_data on;

location / {
    proxy_set_header Early-Data $ssl_early_data;
    proxy_pass http://app;
}
```

```php
final class RejectEarlyData
{
    public function handle(Request $request, Closure $next): Response
    {
        if ($request->header('Early-Data') === '1' && ! $request->isMethodSafe()) {
            abort(425);
        }

        return $next($request);
    }
}
```

Проверка в приложении имеет смысл, только если заголовок `Early-Data` от внешнего клиента прокси
перезаписывает; иначе клиент просто не пришлёт его. Для QUIC в nginx 0-RTT с OpenSSL работает начиная с
nginx 1.29.1 и OpenSSL 3.5.1; документация Traefik 0-RTT не упоминает.

## Миграция соединений

TCP-соединение определяется четвёркой адресов и портов: смена сети (Wi-Fi → LTE) или перевыдача порта на NAT
его обрывает. QUIC-соединение определяется connection ID, который стороны выбирают сами. Пакет с известным
ID, пришедший с нового адреса, продолжает то же соединение после проверки пути (`PATH_CHALLENGE` /
`PATH_RESPONSE`); запросы не перезапускаются, TLS заново не устанавливается.

Что это требует от инфраструктуры:

- балансировщик UDP по хэшу адресов после смены адреса отправит пакет на другой узел, где соединение
  неизвестно. Нужна маршрутизация по connection ID — на балансировщике или на самом сервере;
- в nginx миграцию между воркерами обеспечивает `quic_bpf on` (Linux 5.7+): пакеты маршрутизируются по
  connection ID через eBPF. С версии 1.31.7 это же сохраняет установленные QUIC-соединения при reload;
- ключ для токенов проверки адреса и stateless reset по умолчанию генерируется при каждом reload; на нескольких
  узлах и для переживания перезапуска его задают явно (`quic_host_key`);
- до проверки адреса сервер отправляет не более чем втрое больше байт, чем получил, — защита от усиления
  отражённых атак. Явную проверку адреса включает `quic_retry on` ценой дополнительного RTT.

## Поддержка в nginx и Traefik

| | nginx | Traefik 3.8 |
|---|---|---|
| статус | модуль `ngx_http_v3_module` (с 1.25.0), в документации помечен экспериментальным | опция `http3` на entrypoint |
| сборка | не собирается по умолчанию, нужен `--with-http_v3_module` | входит в бинарник |
| включение | `listen 443 quic reuseport;` рядом с `listen 443 ssl;` | `entryPoints.<name>.http3: {}` |
| порт | UDP, рекомендуется тот же номер, что у HTTPS | UDP-listener на том же порту, что TCP |
| объявление | `Alt-Svc` добавляется вручную | `alt-svc` добавляется автоматически; порт меняет `http3.advertisedPort` |
| условия | OpenSSL 1.1.1+, BoringSSL, LibreSSL или QuicTLS | только роутеры с TLS |
| лимит потоков | `http3_max_concurrent_streams`, по умолчанию 128 | — |
| к бэкенду | HTTP/3 не используется | HTTP/3 не используется |

```nginx
server {
    listen 443 quic reuseport;
    listen 443 ssl;
    http2 on;

    ssl_certificate     /etc/nginx/tls/example.crt;
    ssl_certificate_key /etc/nginx/tls/example.key;

    add_header Alt-Svc 'h3=":443"; ma=86400' always;

    location / {
        proxy_pass http://app;
    }
}
```

```yaml
entryPoints:
  websecure:
    address: ":443"
    http3: {}
```

Чек-лист включения:

- открыть UDP/443 на файрволе, в security group и в `Service` Kubernetes (отдельный порт с `protocol: UDP`);
- оставить HTTP/2 на том же хосте;
- проверить, что стоящий впереди WAF или CDN не завершает соединение сам: тогда HTTP/3 включают на нём, а до
  origin идёт HTTP/1.1 или HTTP/2;
- логировать версию: в nginx переменная `$http3`, в клиенте `curl --http3 -w '%{http_version}\n'`;
- следить за CPU: QUIC реализован в пространстве пользователя, шифрует каждый пакет отдельно и хуже
  использует аппаратные offload-и, чем TCP. В nginx отправку пакетами ускоряет `quic_gso on`.

## Когда включать

- Включать: публичный сайт или мобильное API с пользователями на сетях с потерями и сменой сети; выигрыш виден
  на хвостах распределения (p95, p99), а не на медиане.
- Не тратить время: трафик между сервисами в дата-центре, B2B API с серверными клиентами на стабильных
  каналах, edge уже закрыт CDN, который сам отдаёт HTTP/3.
- Отладка сложнее: заголовки транспорта зашифрованы, `tcpdump` показывает только UDP-датаграммы. Используют
  журналы qlog и выгрузку ключей через `SSLKEYLOGFILE` для Wireshark.

## См. также

- [HTTP](../index.md), [HTTP/2](../http-2/index.md).
- [TLS/SSL](../../../security/certificates/tls-ssl/index.md),
  [TCP/IP](../../../infrastructure/networking/tcp-ip/index.md).
- [nginx](../../../infrastructure/web-servers/nginx/index.md),
  [Traefik](../../../infrastructure/web-servers/traefik/index.md).
- [Idempotency Keys](../../api-design/idempotency/index.md).

## Источники

- [RFC 9114: HTTP/3](https://www.rfc-editor.org/rfc/rfc9114.html)
- [RFC 9000: QUIC: A UDP-Based Multiplexed and Secure Transport](https://www.rfc-editor.org/rfc/rfc9000.html)
- [RFC 9001: Using TLS to Secure QUIC](https://www.rfc-editor.org/rfc/rfc9001.html)
- [RFC 9204: QPACK](https://www.rfc-editor.org/rfc/rfc9204.html)
- [RFC 8470: Using Early Data in HTTP](https://www.rfc-editor.org/rfc/rfc8470.html)
- [RFC 7838: HTTP Alternative Services](https://www.rfc-editor.org/rfc/rfc7838.html)
- [RFC 9460: SVCB and HTTPS DNS Resource Records](https://www.rfc-editor.org/rfc/rfc9460.html)
- [nginx: ngx_http_v3_module](https://nginx.org/en/docs/http/ngx_http_v3_module.html)
- [nginx: ngx_http_ssl_module — ssl_early_data](https://nginx.org/en/docs/http/ngx_http_ssl_module.html#ssl_early_data)
- [Traefik 3.8: EntryPoints — HTTP/3](https://doc.traefik.io/traefik/reference/install-configuration/entrypoints/)
