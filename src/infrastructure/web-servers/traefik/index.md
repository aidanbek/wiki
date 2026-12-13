# Traefik

Reverse proxy и ingress-контроллер, который строит маршруты не из написанного вручную конфига, а из состояния
окружения: меток Docker-контейнеров, объектов Kubernetes, файлов. Написан на Go, статику не раздаёт и
application-сервером не является — только проксирует. Страница сверена с документацией Traefik v3.8
(декабрь 2026).

## Модель

Запрос проходит четыре звена:

| Звено | Что делает | Где задаётся |
|---|---|---|
| EntryPoint | слушает порт (TCP или UDP), задаёт таймауты и доверие к `X-Forwarded-*` | статическая конфигурация |
| Router | сопоставляет запрос с правилом (`Host`, `PathPrefix`, `Header`…) и выбирает service | динамическая |
| Middleware | меняет запрос или ответ либо отклоняет запрос: auth, rate limit, заголовки, пути | динамическая |
| Service | набор backend-адресов, балансировка и health check | динамическая |

Provider — источник динамической конфигурации: `docker`, `kubernetesCRD`, `kubernetesGateway`,
`kubernetesIngress`, `file` и другие. Имена объектов привязаны к провайдеру: middleware из файла в Docker-метке
называется `secure-headers@file`.

Правила роутера в v3: `Host`, `HostRegexp`, `Path`, `PathPrefix`, `PathRegexp`, `Header`, `Method`, `Query`,
`ClientIP` — с `&&`, `||`, `!` и скобками, значения в обратных кавычках. Если запросу подходят несколько
роутеров, побеждает больший `priority`; по умолчанию приоритет равен длине строки правила. Это неочевидно:
``Host(`a.example.com`)`` длиннее, чем ``PathPrefix(`/api`)``, и выиграет, хотя интуитивно путь «специфичнее».
При пересечении правил приоритет задают явно.

## Статическая и динамическая конфигурация

Статическая (в документации v3 — install configuration) читается один раз при старте: entrypoints,
провайдеры, certificate resolvers, логи, метрики. Меняется только рестартом. Задаётся одним из трёх
взаимоисключающих способов: файл (`traefik.yml` в `/etc/traefik/`, `$XDG_CONFIG_HOME/`, `$HOME/.config/` или
рабочем каталоге), аргументы CLI или переменные окружения.

Динамическая (routing configuration) — роутеры, middlewares, services, TLS-сертификаты. Приходит от
провайдеров и применяется на лету, без рестарта и разрыва соединений.

```yaml
entryPoints:
  web:
    address: ":80"
    http:
      redirections:
        entryPoint:
          to: websecure
          scheme: https
          permanent: true
  websecure:
    address: ":443"
    forwardedHeaders:
      trustedIPs:
        - 10.0.0.0/8
    transport:
      lifeCycle:
        requestAcceptGraceTimeout: 10s
        graceTimeOut: 30s
providers:
  docker:
    exposedByDefault: false
  file:
    directory: /etc/traefik/dynamic
    watch: true
certificatesResolvers:
  letsencrypt:
    acme:
      email: ops@example.com
      storage: /data/acme.json
      httpChallenge:
        entryPoint: web
```

Значения, о которые спотыкаются:

- `forwardedHeaders.trustedIPs` — от кого принимать `X-Forwarded-For` и `X-Forwarded-Proto`. Без него
  заголовки от стоящего впереди балансировщика отбрасываются, и backend видит адрес балансировщика, а не
  клиента. `insecure: true` доверяет всем — клиент сможет подделать свой IP.
- Таймауты entrypoint по умолчанию: `readTimeout` 60 секунд, `idleTimeout` 180 секунд, `writeTimeout` не
  ограничен. Загрузка большого файла дольше минуты упрётся в `readTimeout`.
- `graceTimeOut` (дефолт 10 секунд) — сколько Traefik после сигнала остановки ждёт активные запросы, не
  принимая новых. `requestAcceptGraceTimeout` (дефолт 0) — сколько он до этого продолжает принимать запросы,
  чтобы внешний балансировщик успел вывести его из ротации. В Kubernetes их сумма должна быть меньше
  `terminationGracePeriodSeconds` пода Traefik
  (см. [pod lifecycle](../../containerization/k8s/pod-lifecycle/index.md)).
- `exposedByDefault` у Docker-провайдера по умолчанию `true`: каждый контейнер с открытым портом получает
  маршрут ``Host(`<имя-контейнера>`)``. В продакшене выключают и включают контейнеры меткой `traefik.enable`.

## Docker: метки

```yaml
services:
  traefik:
    image: traefik:v3.8
    command:
      - --entryPoints.web.address=:80
      - --entryPoints.websecure.address=:443
      - --providers.docker=true
      - --providers.docker.exposedByDefault=false
      - --certificatesResolvers.letsencrypt.acme.email=ops@example.com
      - --certificatesResolvers.letsencrypt.acme.storage=/data/acme.json
      - --certificatesResolvers.letsencrypt.acme.httpChallenge.entryPoint=web
    ports:
      - "80:80"
      - "443:443"
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock:ro
      - acme:/data
  api:
    image: registry.example.com/shop/api:1.4.2
    labels:
      - traefik.enable=true
      - traefik.http.routers.api.rule=Host(`api.example.com`) && PathPrefix(`/v1`)
      - traefik.http.routers.api.entrypoints=websecure
      - traefik.http.routers.api.tls.certresolver=letsencrypt
      - traefik.http.routers.api.middlewares=api-strip,api-ratelimit
      - traefik.http.middlewares.api-strip.stripprefix.prefixes=/v1
      - traefik.http.middlewares.api-ratelimit.ratelimit.average=100
      - traefik.http.middlewares.api-ratelimit.ratelimit.burst=200
      - traefik.http.services.api.loadbalancer.server.port=8080
volumes:
  acme:
```

- Порт backend определяется автоматически, если у контейнера один открытый порт (при нескольких берётся
  наименьший); иначе нужна метка `loadbalancer.server.port`.
- Доступ к `docker.sock` — это доступ к хосту: скомпрометированный Traefik может запускать контейнеры.
  `:ro` на томе от этого не защищает (ограничивает файл сокета, а не вызовы API). Документация предлагает
  socket-proxy с фильтрацией запросов или доступ к Docker API по TCP/SSH с аутентификацией.
- Если контейнер подключён к нескольким сетям, сеть для проксирования задают `providers.docker.network`
  или меткой `traefik.docker.network`, иначе Traefik может выбрать адрес, до которого не достаёт.

## Kubernetes: IngressRoute

Провайдер `kubernetesCRD` добавляет свои ресурсы в `traefik.io/v1alpha1`: `IngressRoute`, `Middleware`,
`TraefikService`, `TLSOption` и другие. CRD и RBAC ставятся Helm-чартом или отдельными манифестами.

```yaml
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: api-ratelimit
  namespace: shop
spec:
  rateLimit:
    average: 100
    period: 1s
    burst: 200
---
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: api-strip
  namespace: shop
spec:
  stripPrefix:
    prefixes:
      - /v1
---
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: api
  namespace: shop
spec:
  entryPoints:
    - websecure
  routes:
    - kind: Rule
      match: Host(`api.example.com`) && PathPrefix(`/v1`)
      middlewares:
        - name: api-strip
        - name: api-ratelimit
      services:
        - name: api
          port: 80
  tls:
    secretName: api-example-com-tls
```

- В `services` указывается Kubernetes Service, но Traefik по умолчанию балансирует сам по адресам подов из
  EndpointSlice, минуя ClusterIP. Поэтому работают его стратегии (`wrr` — дефолт, `p2c`, `hrw`, `leasttime`),
  sticky-cookie и балансировка на уровне запросов, а не соединений. `nativeLB: true` возвращает
  балансировку Kubernetes.
- Ссылки на ресурсы в других namespace запрещены, пока у провайдера не включён `allowCrossNamespace`
  (дефолт `false`). Общие middlewares при выключенной опции приходится дублировать в каждом namespace.
- Ошибка в `match` или ссылка на несуществующий middleware не отклоняется API-сервером: объект создаётся,
  а маршрут не появляется. Причина видна в логах Traefik и на dashboard, у IngressRoute нет статуса.
- Middlewares применяются в порядке перечисления: в примере сначала срезается `/v1`, потом считается лимит.

### Взвешенная маршрутизация: TraefikService

Веса между версиями сервиса задаёт отдельный ресурс `TraefikService` — в `services` самого IngressRoute поля `weight`
нет. Так делают canary и blue-green без service mesh:

```yaml
apiVersion: traefik.io/v1alpha1
kind: TraefikService
metadata:
  name: api-weighted
  namespace: shop
spec:
  weighted:
    services:
      - name: api-stable
        port: 80
        weight: 95
      - name: api-canary
        port: 80
        weight: 5
---
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: api
  namespace: shop
spec:
  entryPoints:
    - websecure
  routes:
    - kind: Rule
      match: Host(`api.example.com`)
      services:
        - name: api-weighted
          kind: TraefikService
```

- `api-stable` и `api-canary` — обычные Service над двумя Deployment (или ReplicaSet одной выкатки). Вес — доля
  запросов, а не подов: 5 % трафика можно дать одной canary-реплике при двадцати стабильных.
- Распределение — weighted round robin по запросам. Чтобы пользователь не прыгал между версиями, включают `sticky.cookie` — на
  уровне `weighted` и на уровне каждого Service под ним, иначе закрепление работает только на одном этаже.
- Смена весов — правка манифеста; Traefik применяет её без рестарта и разрыва соединений.
- Тот же ресурс умеет `mirroring`: основной сервис получает весь трафик, а копия заданного процента запросов
  уходит на новую версию, ответы копии отбрасываются. Тело запроса при этом буферизуется в памяти — задают
  `maxBodySize`. Зеркалировать можно только идемпотентные запросы или сервис с отдельным хранилищем.
- В Gateway API то же самое выражается полем `weight` у `backendRefs` (см.
  [Kubernetes networking](../../containerization/k8s/networking/index.md)).

Крутить веса вручную имеет смысл для разового эксперимента. Для регулярных выкаток шаги и откат по метрикам
отдают контроллеру progressive delivery — оба работают поверх `TraefikService`:

| | Argo Rollouts | Flagger |
|---|---|---|
| Что описывает выкатку | ресурс `Rollout` вместо `Deployment` | ресурс `Canary` рядом с обычным `Deployment` |
| Связь с Traefik | `trafficRouting.traefik.weightedTraefikServiceName` указывает на готовый `TraefikService` | `provider: traefik`; сам создаёт `TraefikService`, primary/canary Deployment и Service |
| Шаги | явные: `setWeight`, `pause`, анализ между шагами | `stepWeight` и `maxWeight` с интервалом `interval` |
| Решение об откате | `AnalysisTemplate` (запросы к Prometheus и другим источникам) | `metrics` с порогами, `threshold` — допустимое число неудачных проверок |
| Цена входа | манифесты переписываются на `Rollout` | манифесты остаются, но появляются объекты `-primary` |

В обоих случаях IngressRoute ссылается на `TraefikService`, а не на Service, и веса в Git не хранят: их меняет
контроллер, и GitOps-оператор иначе будет считать ресурс рассинхронизированным.

## Kubernetes: Gateway API

Провайдер `kubernetesGateway` в v3.8 поддерживает Gateway API v1.7.0 (канал Standard): `HTTPRoute`,
`GRPCRoute`, `TCPRoute`, `TLSRoute`, `BackendTLSPolicy`, `ListenerSet`. Сами CRD Gateway API ставятся отдельно.

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: GatewayClass
metadata:
  name: traefik
spec:
  controllerName: traefik.io/gateway-controller
---
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: public
  namespace: infra
spec:
  gatewayClassName: traefik
  listeners:
    - name: websecure
      protocol: HTTPS
      port: 443
      tls:
        certificateRefs:
          - name: wildcard-example-com-tls
      allowedRoutes:
        namespaces:
          from: All
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: api
  namespace: shop
spec:
  parentRefs:
    - name: public
      namespace: infra
  hostnames:
    - api.example.com
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /v1
      filters:
        - type: ExtensionRef
          extensionRef:
            group: traefik.io
            kind: Middleware
            name: api-ratelimit
      backendRefs:
        - name: api
          port: 80
```

- Порт listener-а должен совпадать с портом entrypoint Traefik, иначе listener не будет обслуживаться. Если
  entrypoint внутри пода слушает `:8443`, а наружу 443 отдаёт Service, в Gateway пишут 8443.
- Возможности Traefik сверх спецификации подключаются фильтром `ExtensionRef` на `Middleware`; для этого
  должен быть включён и провайдер `kubernetesCRD`.
- У Gateway и HTTPRoute, в отличие от IngressRoute, есть `status` с условиями `Accepted`/`ResolvedRefs`.

Что выбирать: IngressRoute даёт все возможности Traefik и привязывает манифесты к нему; Gateway API переносим
между реализациями и разделяет ответственность за точку входа и маршруты, но всё нестандартное всё равно
уходит в `ExtensionRef`. Третий вариант — провайдер `kubernetesIngress` для обычных Ingress. В v3.8 есть и
`kubernetesIngressNGINX`: он понимает многие аннотации ingress-nginx и предназначен для переезда с этого
контроллера, поддержка которого закончилась в марте 2026 года. Общая картина Ingress и Gateway API — в
[Kubernetes networking](../../containerization/k8s/networking/index.md).

## TLS и ACME

Сертификат для роутера берётся из одного из двух источников.

Готовый сертификат: файл в динамической конфигурации, Secret типа `kubernetes.io/tls` (`tls.secretName` в
IngressRoute, `certificateRefs` в Gateway). Traefik выбирает сертификат по SNI среди всех загруженных.
Минимальная версия TLS, наборы шифров и mTLS задаются ресурсом `TLSOption`; опция с именем `default`
применяется ко всем роутерам без явной ссылки.

Certificate resolver (ACME): Traefik сам получает и продлевает сертификаты Let's Encrypt для доменов из
правила `Host` роутера, на котором указан `tls.certResolver`.

| Challenge | Требование | Wildcard |
|---|---|---|
| `httpChallenge` | entrypoint доступен Let's Encrypt на порту 80 | нет |
| `tlsChallenge` | Traefik доступен на порту 443 | нет |
| `dnsChallenge` | API DNS-провайдера | да, только этот способ |

- Сертификаты и ключ аккаунта лежат в файле `storage` (`acme.json`). Потерять том — значит запросить всё
  заново и рисковать упереться в лимиты Let's Encrypt; на время отладки `caServer` переключают на staging.
- Сертификат продлевается за 30 дней до истечения (при сроке действия 90 дней).
- Встроенный ACME рассчитан на один экземпляр: несколько реплик Traefik не делят между собой ни файл, ни
  ответы на challenge. Для отказоустойчивой установки в Kubernetes документация предлагает cert-manager
  (он кладёт сертификат в Secret, который читают все реплики) либо Traefik Enterprise.

## Типовые middlewares

```yaml
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: secure-headers
spec:
  headers:
    stsSeconds: 31536000
    stsIncludeSubdomains: true
    contentTypeNosniff: true
    frameDeny: true
    referrerPolicy: strict-origin-when-cross-origin
    customRequestHeaders:
      X-Request-Source: edge
---
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: per-client-ratelimit
spec:
  rateLimit:
    average: 300
    period: 1m
    burst: 50
    sourceCriterion:
      ipStrategy:
        depth: 1
---
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: sso
spec:
  forwardAuth:
    address: http://auth.shop.svc.cluster.local/verify
    trustForwardHeader: true
    authResponseHeaders:
      - X-User-Id
```

- **rateLimit** — token bucket: скорость пополнения `average / period`, ёмкость `burst` (дефолты: `average: 0` —
  без ограничения, `period: 1s`, `burst: 1`). Ключ по умолчанию — адрес соединения; за внешним балансировщиком
  это один адрес на всех, поэтому нужен `sourceCriterion.ipStrategy.depth` (номер IP в `X-Forwarded-For`
  справа) или `requestHeaderName`. Счётчики локальны для экземпляра: при трёх репликах фактический лимит втрое
  выше. Общий лимит даёт опция `redis`. Алгоритмы и место лимитов в системе — в
  [rate limiting](../../resilience/rate-limiting/index.md).
- **headers** — заголовки безопасности и произвольные заголовки запроса и ответа; пустое значение удаляет
  заголовок.
- **stripPrefix** — срезает префикс пути и кладёт его в `X-Forwarded-Prefix`. Backend, который генерирует
  абсолютные ссылки и редиректы, должен этот заголовок учитывать.
- **forwardAuth** — перед проксированием отправляет запрос на `address`. Ответ 2xx — запрос идёт дальше, и
  заголовки из `authResponseHeaders` копируются в него; любой другой ответ возвращается клиенту как есть.
  Сервис авторизации получает `X-Forwarded-Method`, `-Proto`, `-Host`, `-Uri`, `-For`. Это синхронный вызов
  на каждый запрос: его задержка и доступность прибавляются ко всем маршрутам с этим middleware. Опция
  `trustForwardHeader` в v3.8 помечена deprecated; документация рекомендует настраивать доверенные адреса на
  entrypoint и ставить её в `true`.

## Отличия от nginx

| | Traefik | nginx |
|---|---|---|
| Конфигурация маршрутов | собирается из провайдеров, применяется на лету | файлы, применяются через `reload` |
| Обнаружение backend-ов | встроено: Docker, Kubernetes, Consul и другие | статический `upstream` или внешняя генерация конфига |
| Сертификаты | встроенный ACME-клиент | внешний клиент (certbot и аналоги) |
| Статика, FastCGI, кэш ответов | нет | есть |
| Расширение логики | набор middlewares, плагины | директивы, `map`, `njs`, Lua в OpenResty |
| Диагностика маршрутов | dashboard и API показывают итоговую конфигурацию | итог — это сам конфиг (`nginx -T`) |

Практический вывод:

- Traefik выбирают как edge-прокси там, где backend-ы появляются и исчезают сами: Docker Compose, Kubernetes.
  Маршрут описывается рядом с сервисом и не требует правки общего конфига.
- nginx остаётся там, где нужно то, чего Traefik не умеет: раздача статики, FastCGI к PHP-FPM, кэширование
  ответов, тонкая работа с буферами. Обычная связка для PHP — Traefik на входе в кластер, а в поде nginx
  перед PHP-FPM.
- Цена динамики — неявность. В nginx конфиг и есть источник правды; в Traefik итоговая таблица маршрутов
  складывается из меток и объектов, написанных разными людьми. Конфликт правил или приоритетов ищут на
  dashboard, а не в одном файле.

## См. также

- [Nginx](../nginx/index.md) — событийный сервер и reverse proxy.
- [Proxy](../../networking/proxy/index.md) — reverse proxy как сетевая роль.
- [Load balancers](../../networking/load-balancers/index.md) — алгоритмы балансировки и health checks.
- [TLS/SSL](../../../security/certificates/tls-ssl/index.md) — сертификаты и рукопожатие.

## Источники

- [Traefik: Configuration Overview](https://doc.traefik.io/traefik/getting-started/configuration-overview/)
- [Traefik: EntryPoints](https://doc.traefik.io/traefik/reference/install-configuration/entrypoints/)
- [Traefik: Docker provider](https://doc.traefik.io/traefik/reference/install-configuration/providers/docker/)
- [Traefik: IngressRoute](https://doc.traefik.io/traefik/reference/routing-configuration/kubernetes/crd/http/ingressroute/)
- [Traefik: TraefikService](https://doc.traefik.io/traefik/reference/routing-configuration/kubernetes/crd/http/traefikservice/)
- [Argo Rollouts: Traefik](https://argo-rollouts.readthedocs.io/en/stable/features/traffic-management/traefik/) и
  [Flagger: Traefik Canary Deployments](https://docs.flagger.app/tutorials/traefik-progressive-delivery)
- [Traefik: Kubernetes Gateway API provider](https://doc.traefik.io/traefik/reference/install-configuration/providers/kubernetes/kubernetes-gateway/)
- [Traefik: ACME certificate resolvers](https://doc.traefik.io/traefik/reference/install-configuration/tls/certificate-resolvers/acme/)
- [Traefik: RateLimit](https://doc.traefik.io/traefik/reference/routing-configuration/http/middlewares/ratelimit/)
- [Traefik: ForwardAuth](https://doc.traefik.io/traefik/reference/routing-configuration/http/middlewares/forwardauth/)
