# Networking: Service, DNS, Ingress, Gateway API, NetworkPolicy

IP пода живёт столько же, сколько под. Всё остальное в сетевой модели Kubernetes — способы получить стабильный
адрес поверх меняющегося набора подов: Service внутри кластера, Ingress или Gateway API снаружи. Статусы и
дефолты сверены с документацией Kubernetes 1.37 и Gateway API v1.7.0 (октябрь 2026).

## Service

```yaml
apiVersion: v1
kind: Service
metadata:
  name: api
spec:
  type: ClusterIP
  selector:
    app.kubernetes.io/name: api
  ports:
    - name: http
      port: 80
      targetPort: http
---
apiVersion: v1
kind: Service
metadata:
  name: api-headless
spec:
  clusterIP: None
  selector:
    app.kubernetes.io/name: api
  ports:
    - name: http
      port: 8080
```

| Тип | Что даёт | Когда |
|---|---|---|
| `ClusterIP` (дефолт) | виртуальный IP, доступный только внутри кластера | связь сервис → сервис |
| `NodePort` | тот же ClusterIP плюс порт на каждом узле, диапазон по умолчанию 30000–32767 | внешний балансировщик, которым управляют вручную |
| `LoadBalancer` | NodePort плюс балансировщик от облака или MetalLB | вход в кластер: обычно один на ingress-контроллер |
| `ExternalName` | CNAME на внешнее имя, без проксирования | алиас для внешней БД; с HTTP/HTTPS ломается на `Host` и SNI |
| headless (`clusterIP: None`) | DNS отдаёт IP всех готовых подов, виртуального IP нет | StatefulSet, клиентская балансировка, gRPC |

Что стоит помнить:

- `targetPort` может быть именем порта контейнера. Тогда номер порта меняется в Deployment без правки Service.
- Service без подходящих подов создаётся без ошибок. Опечатка в `selector` выглядит как connection refused
  или таймаут; проверка — есть ли адреса в EndpointSlice (команды ниже).
- ClusterIP — это правила kube-proxy на каждом узле, а не процесс. Режим по умолчанию на 1.37 — `iptables`
  (backend выбирается случайно), в будущих версиях дефолтом станет `nftables`; режим `ipvs` с 1.35 deprecated.
- Балансировка идёт на уровне соединения, а не запроса. Долгоживущее соединение (gRPC, HTTP/2, keep-alive пул)
  остаётся на том поде, куда попало при установке: новые реплики после scale up не получают трафик от старых
  клиентов. Решения — headless Service и балансировка на клиенте, L7-прокси или
  [service mesh](../../../networking/service-mesh/index.md), ограничение времени жизни соединения.
- `externalTrafficPolicy: Local` у NodePort/LoadBalancer направляет трафик только на поды того же узла; при
  `Cluster` (дефолт) возможен лишний hop на другой узел.

## CNI и kube-proxy

Kubernetes сам сеть не строит. Это делают два компонента:

| | Задача | Без него |
|---|---|---|
| CNI-плагин (Calico, Cilium, Flannel) | даёт поду адрес и связывает поды на разных узлах | под висит в `ContainerCreating`, узел `NotReady` |
| kube-proxy | превращает ClusterIP в адрес пода | поды доступны по своим адресам, сервисы — нет |

- Плагин либо упаковывает пакеты в туннель (VXLAN), либо раздаёт маршруты (BGP). Туннель работает в любой сети, но
  уменьшает [MTU](../../../networking/tcp-ip/index.md#Размер-пакета).
- NetworkPolicy применяет тоже плагин. Flannel сам их не поддерживает: объект создаётся без ошибки и ничего не запрещает.
- Cilium умеет заменять kube-proxy.

Раздел, кроме режимов kube-proxy, — по памяти.

## EndpointSlice

Service с селектором control plane превращает в объекты EndpointSlice — списки IP подов, до 100 адресов в
каждом. Старый API Endpoints deprecated с 1.33. У каждого адреса три условия:

- `serving` — под проходит readiness;
- `terminating` — у пода выставлен `deletionTimestamp`;
- `ready` — serving и не terminating; именно его используют прокси для обычного трафика.

Адрес завершающегося пода не исчезает сразу, а получает `ready: false, terminating: true` — на этом построен
graceful shutdown (см. [pod-lifecycle](../pod-lifecycle/index.md)).

```bash
kubectl get endpointslices --selector=kubernetes.io/service-name=api
kubectl get endpointslices --selector=kubernetes.io/service-name=api \
  -o jsonpath='{range .items[*].endpoints[*]}{.addresses[0]}{" "}{.conditions}{"\n"}{end}'
```

## DNS

Кластерный DNS (обычно CoreDNS) создаёт запись для каждого Service:

| Имя | Откуда резолвится |
|---|---|
| `api` | только из того же namespace |
| `api.shop` | из любого namespace |
| `api.shop.svc.cluster.local` | полное имя; `cluster.local` — домен кластера по умолчанию |
| `_http._tcp.api.shop.svc.cluster.local` | SRV-запись именованного порта |
| `db-0.db-headless.shop.svc.cluster.local` | конкретный под StatefulSet за headless Service |

Короткие имена работают благодаря `/etc/resolv.conf`, который kubelet кладёт в под при `dnsPolicy:
ClusterFirst` (дефолт):

```text
nameserver 10.32.0.10
search shop.svc.cluster.local svc.cluster.local cluster.local
options ndots:5
```

`ndots:5` означает: имя, в котором меньше пяти точек, сначала пробуется со всеми суффиксами из `search`.
Запрос к `api.example.com` из пода — это сначала `api.example.com.shop.svc.cluster.local`, затем ещё два
суффикса, и только потом само имя; каждая попытка — отдельные запросы A и AAAA. Под нагрузкой с множеством
исходящих вызовов это заметная доля работы CoreDNS и лишние миллисекунды на каждое новое соединение.
Варианты: писать внешние имена с точкой на конце (`api.example.com.`), снизить `ndots` для конкретного пода
через `dnsConfig`, держать постоянные соединения.

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: dns-demo
spec:
  dnsConfig:
    options:
      - name: ndots
        value: "2"
  containers:
    - name: app
      image: registry.example.com/shop/api:1.4.2
```

Клиент headless Service получает набор A-записей и кэширует его по своим правилам: рантайм, который резолвит
имя один раз при старте, не увидит новых подов. Общие свойства DNS — в
[DNS](../../../networking/dns/index.md), место Kubernetes среди подходов к обнаружению сервисов — в
[service discovery](../../../../distributed-systems/service-discovery/index.md).

## Ingress

Ingress описывает HTTP-маршрутизацию снаружи к Service; исполняет его ingress-контроллер, которого в кластере
может и не быть — без него объект ничего не делает.

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: api
spec:
  ingressClassName: traefik
  tls:
    - hosts:
        - api.example.com
      secretName: api-example-com-tls
  rules:
    - host: api.example.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: api
                port:
                  name: http
```

- `pathType` обязателен: `Exact`, `Prefix` (по сегментам пути) или `ImplementationSpecific`.
- TLS — только порт 443 и терминация на контроллере; Secret типа `kubernetes.io/tls` с ключами `tls.crt` и
  `tls.key` в том же namespace.
- Всё, чего нет в спецификации (rewrite, rate limit, таймауты, canary), делается аннотациями конкретного
  контроллера и не переносится между ними.

Статус: API Ingress заморожен — новых возможностей не будет, удалять его проект не планирует, а развитие идёт
в Gateway API. Контроллер ingress-nginx, который долго был стандартом де-факто, с марта 2026 года не получает
обновлений и исправлений безопасности: его аннотации нужно переносить на другой контроллер или на Gateway API.
Как выглядит маршрутизация в одном из контроллеров — в [Traefik](../../../web-servers/traefik/index.md).

## Gateway API

Gateway API — набор CRD, который ставится в кластер отдельно, вместе с контроллером-реализацией. Stable-виды
в `gateway.networking.k8s.io/v1`: GatewayClass, Gateway, HTTPRoute, GRPCRoute. Главное отличие от Ingress —
разделение ролей: точку входа (порты, сертификаты, кто может к ней подключаться) описывает владелец кластера
в `Gateway`, а маршруты — команда сервиса в `HTTPRoute` в своём namespace.

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: public
  namespace: infra
spec:
  gatewayClassName: traefik
  listeners:
    - name: https
      protocol: HTTPS
      port: 443
      hostname: "*.example.com"
      tls:
        mode: Terminate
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
            value: /v2
      backendRefs:
        - name: api-v2
          port: 80
          weight: 10
        - name: api
          port: 80
          weight: 90
    - backendRefs:
        - name: api
          port: 80
```

То, что в Ingress требовало аннотаций, здесь часть спецификации: веса для canary (первое правило отправляет
10% трафика `/v2` на новый Service), сопоставление по заголовкам и методам, изменение заголовков, редиректы.
Для нового кластера или новой точки входа Gateway API — выбор по умолчанию; существующие Ingress продолжают
работать, а их перенос — разовая конвертация, API не совместимы.

Состояние маршрута видно в статусе, и смотреть туда нужно первым делом, если маршрут «не работает»:

```bash
kubectl get gateway --namespace=infra
kubectl get httproute api --namespace=shop -o jsonpath='{.status.parents[*].conditions}'
```

Условие `Accepted=False` означает, что Gateway маршрут не принял (не тот namespace в `allowedRoutes`, не
совпал hostname), `ResolvedRefs=False` — что не найден Service или порт из `backendRefs`.

## NetworkPolicy

По умолчанию любой под может соединиться с любым. NetworkPolicy ограничивает это, но исполняет её сетевой
плагин (CNI): если плагин политики не поддерживает, объект создастся и не будет иметь никакого эффекта.

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny
  namespace: shop
spec:
  podSelector: {}
  policyTypes:
    - Ingress
    - Egress
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: api
  namespace: shop
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: api
  policyTypes:
    - Ingress
    - Egress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: infra
          podSelector:
            matchLabels:
              app.kubernetes.io/name: traefik
      ports:
        - protocol: TCP
          port: http
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
    - to:
        - podSelector:
            matchLabels:
              app.kubernetes.io/name: postgres
      ports:
        - protocol: TCP
          port: 5432
```

- Под становится изолированным в направлении, как только его выбрала хотя бы одна политика с этим
  `policyTypes`. Политики складываются: разрешено объединение всех правил, запрещающих правил нет.
- `default-deny` на egress блокирует и DNS. Без первого egress-правила из примера приложение падает не на
  соединении с БД, а на резолве имени — по таймауту, что легко принять за проблему DNS.
- `namespaceSelector` и `podSelector` в одном элементе списка `from` — это «и» (поды с меткой в этом
  namespace). Если поставить перед `podSelector` дефис, получится два элемента и «или»: любой под из namespace
  `infra` плюс поды с меткой из своего namespace. Ошибка в один символ, YAML остаётся валидным.
- Метку `kubernetes.io/metadata.name` control plane ставит на каждый namespace сам — по ней выбирают
  namespace по имени.
- Политика работает на уровне IP и портов (L3/L4). TLS, пути и методы HTTP — задача service mesh или
  ingress-контроллера.

## Проверка из пода

```bash
kubectl run netcheck --rm -it --restart=Never --image=busybox:1.36 --namespace=shop -- sh
kubectl debug -it api-7d9c5b6f4-x2k8p --image=busybox:1.36 --target=app --namespace=shop
kubectl port-forward service/api 8080:80 --namespace=shop
```

Первая команда поднимает временный под, вторая подключает отладочный контейнер к сетевому namespace
существующего пода — это важно при NetworkPolicy, потому что правила зависят от меток пода. Третья
пробрасывает порт Service на локальную машину в обход Ingress. Внутри:

```bash
cat /etc/resolv.conf
nslookup api.shop.svc.cluster.local
nslookup api-headless
wget -qO- -T 3 http://api.shop/healthz
nc -zv -w 3 postgres 5432
```

Порядок диагностики «сервис недоступен»: резолвится ли имя → есть ли ready-адреса в EndpointSlice → отвечает
ли под напрямую по IP → отвечает ли ClusterIP → не режет ли NetworkPolicy → что в статусе Ingress/HTTPRoute и
логах контроллера.

## См. также

- [Load balancers](../../../networking/load-balancers/index.md) — L4 и L7, алгоритмы, health checks.
- [Proxy](../../../networking/proxy/index.md) — reverse proxy и проброс IP клиента.
- [Scaling and availability](../scaling-and-availability/index.md) — как реплики распределяются по узлам и зонам.

## Источники

- [Service](https://kubernetes.io/docs/concepts/services-networking/service/)
- [Virtual IPs and Service Proxies](https://kubernetes.io/docs/reference/networking/virtual-ips/)
- [EndpointSlices](https://kubernetes.io/docs/concepts/services-networking/endpoint-slices/)
- [DNS for Services and Pods](https://kubernetes.io/docs/concepts/services-networking/dns-pod-service/)
- [Ingress](https://kubernetes.io/docs/concepts/services-networking/ingress/)
- [Gateway API](https://kubernetes.io/docs/concepts/services-networking/gateway/)
- [Network Policies](https://kubernetes.io/docs/concepts/services-networking/network-policies/)
- [Traefik & Ingresses with NGINX Annotations](https://doc.traefik.io/traefik/reference/install-configuration/providers/kubernetes/kubernetes-ingress-nginx/)
