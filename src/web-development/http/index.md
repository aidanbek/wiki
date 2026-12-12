# HTTP

HyperText Transfer Protocol — протокол прикладного уровня, на котором стоит весь веб. Модель проста: клиент шлёт
request, сервер отвечает response.

## Структура сообщения

- Request: метод + URL + заголовки + тело.
- Response: status code + заголовки + тело.
- Методы: GET, POST, PUT, DELETE, PATCH, HEAD, OPTIONS.

## Status codes

- 1xx informational, 2xx success, 3xx redirect, 4xx client error, 5xx server error.
- Заголовки несут метаданные: Content-Type, Authorization, Cache-Control.

## Версии протокола

- HTTP/1.1 — persistent connections, chunked transfer.
- HTTP/2 — multiplexing, сжатие заголовков; server push на практике мёртв (в Chrome выключен с версии 106),
  вместо него — `103 Early Hints` и preload.
- HTTP/3 — поверх QUIC (UDP), быстрее установка соединения.

## Подстраницы

- [HTTP/2](http-2/index.md) — мультиплексирование запросов в одном соединении.
- [HTTP/3 (QUIC)](http-3/index.md) — HTTP поверх UDP без head-of-line blocking.
