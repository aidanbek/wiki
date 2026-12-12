# Web Servers

Программы, принимающие HTTP-запросы и отдающие ответы: статику напрямую, динамику — проксируя на приложение. Часто
работают как reverse proxy и точка терминации TLS перед application-серверами.

## Разделы

- [Nginx](nginx/index.md) — событийный сервер/reverse proxy, силён под высокой конкуренцией.
- [Apache](apache/index.md) — зрелый модульный сервер с гибкой per-directory конфигурацией.

## Типичные роли

- Раздача статики и кэширование.
- Reverse proxy и балансировка к application-серверам (PHP-FPM, uWSGI, Node).
- Терминация TLS/SSL, сжатие, заголовки безопасности.

## Как выбирать

- Высокая конкуренция, раздача статики, роль фронтенда-прокси → Nginx.
- Нужны .htaccess, богатая экосистема модулей и привычная конфигурация → Apache.

## См. также

- [Proxy](../networking/proxy/index.md) — forward и reverse proxy как сетевая роль.
- [Load-Balancers](../networking/load-balancers/index.md) — алгоритмы балансировки, L4/L7, health checks.
