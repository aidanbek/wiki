# Service Discovery

Механизм, который позволяет сервисам находить друг друга в сети динамически. В микросервисах адреса (IP:port) постоянно
меняются при масштабировании, рестартах и переезде подов — хардкодить их нельзя.

## Как устроено

- **Service registry** — хранит актуальную карту: какой сервис на каких адресах сейчас доступен.
- При старте инстанс **регистрируется**, при остановке — снимается с регистрации.
- **Health checks** выявляют упавшие инстансы и убирают их из выдачи.

## Два паттерна обнаружения

- **Client-side discovery** — клиент сам запрашивает registry и выбирает инстанс (балансировка на клиенте). Гибко, но
  логика размазана по клиентам.
- **Server-side discovery** — клиент идёт на load balancer / DNS, а тот сам ходит в registry. Клиент проще, но
  появляется ещё один компонент на пути.

## Реализации

- Registry обычно держат в сервисе координации — etcd, Consul или ZooKeeper (см.
  [coordination-services](../coordination-services/index.md)).
- Consul даёт discovery + health checks + KV + service mesh из коробки; etcd и ZooKeeper — согласованное хранилище,
  поверх которого discovery строят сами.
- В Kubernetes discovery — это Service + DNS: состояние кластера лежит в etcd, но приложения в него не ходят
  (см. [Kubernetes networking](../../infrastructure/containerization/k8s/networking/index.md)).
- Под капотом этих систем — [consensus](../consensus/index.md) (Raft/ZAB) для согласованности registry.
