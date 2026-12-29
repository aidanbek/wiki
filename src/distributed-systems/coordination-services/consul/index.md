# Consul

Реестр сервисов с проверками здоровья, DNS, KV-хранилищем и service mesh. Продукт HashiCorp (с февраля 2025 — часть IBM).
С версии 1.17 лицензия BSL 1.1, это не open source.

## Устройство

- Агент стоит на каждом узле и проверяет сервисы этого узла.
- 3 или 5 серверов хранят каталог, согласие между ними — [Raft](../../consensus/raft/index.md).
- Кто жив, узлы выясняют через [gossip](../../gossip-protocols/index.md).

## Зарегистрировать сервис

```bash
curl -X PUT http://127.0.0.1:8500/v1/agent/service/register -d '{
  "ID": "web-1",
  "Name": "web",
  "Address": "172.31.77.21",
  "Port": 80,
  "Check": {
    "HTTP": "http://172.31.77.21/",
    "Interval": "2s",
    "Timeout": "1s",
    "DeregisterCriticalServiceAfter": "1m"
  }
}'
```

Без `DeregisterCriticalServiceAfter` умершие экземпляры копятся в каталоге.

## Найти

```bash
dig @127.0.0.1 -p 8600 web.service.consul A
dig @127.0.0.1 -p 8600 web.service.consul SRV
```

```text
web.service.consul.  0  IN  A    172.31.77.21
web.service.consul.  0  IN  A    172.31.77.22
web.service.consul.  0  IN  SRV  1 1 80 ac1f4d15.addr.dc1.consul.
```

TTL равен нулю, но клиент может помнить адрес сам — [Service Discovery](../../service-discovery/index.md).

Остановили второй экземпляр. Через 4 секунды API показывает:

```text
web-1  passing
web-2  critical
```

В ответы DNS экземпляр в состоянии `critical` не попадает. По HTTP нужен явный фильтр:
`/v1/health/service/web?passing`. Без него придут и мёртвые.

## На что смотреть

- Проверка идёт с того узла, где стоит агент. Она не покажет, что сервис недоступен соседям.
- Чтение по умолчанию может ненадолго отдать старое. Строгий режим — `?consistent`, быстрый — `?stale`.
- KV — для настроек, не для данных: значение до 512 КБ.
- Без ACL любой, кто видит порт 8500, меняет каталог.

## Когда выбирать

- Сервисы на виртуальных машинах или наполовину в Kubernetes, несколько дата-центров.
- Всё в Kubernetes — `Service` и DNS уже есть, второй реестр не нужен.
- Нужно только хранилище с блокировками — [etcd](../etcd/index.md).

## Проверка примеров

Consul 2.1.1, один агент в режиме `-dev`: регистрация, A и SRV, падение экземпляра. Кластер, ACL и mesh не
запускались, предел значения KV — по памяти.

## Источники

- [Consul: Service configuration](https://developer.hashicorp.com/consul/docs/reference/service)
- [Consul: Consistency modes](https://developer.hashicorp.com/consul/api-docs/features/consistency)
