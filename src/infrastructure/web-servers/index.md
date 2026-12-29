# Web Servers

Принимают HTTP и отдают файл, вызывают приложение или передают запрос дальше.

## Разделы

- [Путь запроса](request-path/index.md) — WAF, Traefik, nginx и PHP-FPM вместе: кто ответил ошибкой.
- [Nginx](nginx/index.md) — конфиг для Laravel, выбор `location`, повторы, коды 499/502/504.
- [Traefik](traefik/index.md) — маршруты из Docker и Kubernetes, ACME.
- [Apache](apache/index.md) — для старых систем и переезда с них.

PHP-FPM — расчёт пула, slowlog, очередь — в [PHP Runtime](../../languages/php/runtime/index.md#php-fpm).

## Что выбрать

| | Сильная сторона | FastCGI | Статика | Настройка |
|---|---|---|---|---|
| nginx | универсальный, перед PHP-FPM | да | да | файлы, reload |
| Traefik | вход в кластер, сам находит сервисы | нет | нет | метки и объекты Kubernetes |
| Caddy | HTTPS без настройки, короткий конфиг | да | да | файл или API |
| HAProxy | балансировка TCP и HTTP, подробная статистика | да | нет | файл, reload |
| Envoy | основа service mesh, gRPC, управление по API | через расширение | нет | API, вручную неудобно |
| FrankenPHP | сервер и PHP в одном процессе (на базе Caddy) | не нужен | да | файл Caddy |

| Задача | Выбор |
|---|---|
| Laravel на PHP-FPM | nginx в поде, Traefik на входе |
| Laravel Octane | FrankenPHP, на входе Traefik |
| Один сервер без кластера | Caddy или nginx с certbot |
| Балансировка PostgreSQL и других TCP-сервисов | HAProxy |
| Mesh | Envoy внутри Istio, отдельно не ставят |

Второй прокси ради «лучшей производительности» не добавляют: каждый узел — ещё один таймаут, лог и источник 502.

Таблицы — по памяти, замеров сравнения нет.

## См. также

- [Proxy](../networking/proxy/index.md), [Load Balancers](../networking/load-balancers/index.md).
- [Kubernetes networking](../containerization/k8s/networking/index.md) — Ingress и Gateway API.
