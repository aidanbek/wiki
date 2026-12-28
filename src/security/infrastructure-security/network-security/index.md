# Network Security

Сеть решает, кто с кем вообще может соединиться. Аутентификацию она не заменяет, но уменьшает число тех, кто
доберётся до уязвимости.

## Сегменты

| Сегмент | Входящие | Исходящие |
|---|---|---|
| Вход (WAF, ingress) | Интернет, 443 | Только приложения |
| Приложения | Только вход | Базы, брокер, список внешних адресов |
| Данные | Только приложения | Почти ничего |
| Управление | VPN или bastion | Всё остальное |

Исходящий трафик ограничивают реже, а зря: без него не выгрузить данные и не скачать вторую часть атаки. От
[SSRF](../../application-security/ssrf/index.md) он тоже защищает.

## Kubernetes

Базовое правило — запрет по умолчанию ([пример](../../zero-trust/index.md)), дальше явные разрешения:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: api
spec:
  podSelector:
    matchLabels: {app: api}
  policyTypes: [Ingress, Egress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels: {kubernetes.io/metadata.name: traefik}
      ports: [{port: 8080}]
  egress:
    - to:
        - namespaceSelector:
            matchLabels: {kubernetes.io/metadata.name: kube-system}
      ports: [{port: 53, protocol: UDP}, {port: 53, protocol: TCP}]
    - to:
        - podSelector:
            matchLabels: {app: postgres}
      ports: [{port: 5432}]
```

- Элементы внутри одного `from` через дефис объединяются по «или». `namespaceSelector` и `podSelector` в **одном**
  элементе — по «и». Лишний дефис открывает доступ всему namespace.
- Доменных имён в стандартной политике нет, только адреса. Правила по именам дают Cilium и Calico или исходящий прокси.
- Политику проверяют попыткой соединиться, которая должна не пройти.

Подробнее — [сеть Kubernetes](../../../infrastructure/containerization/k8s/networking/index.md).

## Что не должно быть видно из интернета

PostgreSQL, Redis, Elasticsearch, интерфейс RabbitMQ, Kubernetes API, метрики, панели администрирования.

```bash
nmap -Pn -p- --open <свой адрес>
```

Сканируют снаружи и по расписанию. Docker публикует порт (`-p 5432:5432`) в обход правил `ufw`, поэтому «файрвол
включён» ничего не доказывает. Публикуют на `127.0.0.1`.

## Доступ людей

VPN пускает в сеть целиком, прокси с проверкой личности — к одному приложению. Второе предпочтительнее. К базе — через
bastion под личной учётной записью и с журналом.

## Обнаружение

- Соединения, отклонённые политикой: внезапный рост у одного пода — сигнал взлома или ошибки в выкладке.
- Новые внешние адреса у сервиса.
- WAF — фильтр известных атак и время на исправление, но не само исправление.

## См. также

- [DDoS Mitigation](../../ddos-mitigation/index.md), [mTLS](../../mtls/index.md).

## Источники

- [Kubernetes: Network Policies](https://kubernetes.io/docs/concepts/services-networking/network-policies/)
- [Docker: Packet filtering and firewalls](https://docs.docker.com/engine/network/packet-filtering-firewalls/)
