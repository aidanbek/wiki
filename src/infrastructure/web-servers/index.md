# Web Servers

Программы, принимающие HTTP-запросы и отдающие ответы: статику напрямую, динамику — проксируя на приложение. Часто
работают как reverse proxy и точка терминации TLS перед application-серверами.

## Разделы

- [Nginx](nginx/index.md) — событийный сервер/reverse proxy, силён под высокой конкуренцией.
- [Apache](apache/index.md) — зрелый модульный сервер с гибкой per-directory конфигурацией.
- [Traefik](traefik/index.md) — reverse proxy с динамической конфигурацией из Docker и Kubernetes, встроенный ACME.

## Типичные роли

- Раздача статики и кэширование.
- Reverse proxy и балансировка к application-серверам (PHP-FPM, uWSGI, Node).
- Терминация TLS/SSL, сжатие, заголовки безопасности.

## Как выбирать

- Высокая конкуренция, раздача статики, роль фронтенда-прокси → Nginx.
- Нужны .htaccess, богатая экосистема модулей и привычная конфигурация → Apache.
- Backend-ы появляются и исчезают сами (Docker Compose, Kubernetes), маршруты описываются рядом с сервисом →
  Traefik на входе; статику и FastCGI при этом по-прежнему отдаёт Nginx.

## См. также

- [Proxy](../networking/proxy/index.md) — forward и reverse proxy как сетевая роль.
- [Load-Balancers](../networking/load-balancers/index.md) — алгоритмы балансировки, L4/L7, health checks.
- [Kubernetes networking](../containerization/k8s/networking/index.md) — Ingress и Gateway API, для которых
  прокси выступает контроллером.
