# Distributed Systems

Системы, где компоненты работают на разных узлах и общаются по сети. Сеть ненадёжна, узлы падают независимо, а единого
времени нет. Отсюда три главные темы: согласованность, координация и частичные отказы.

## Разделы

- [Failure Detection](failure-detection/index.md) — модели отказов, heartbeat, таймауты и ложные срабатывания.
- [Consistency](consistency/index.md) — модели согласованности: strong, causal, eventual.
- [Consensus](consensus/index.md) — согласованный выбор значения группой узлов (Paxos, Raft).
- [Leader Election](leader-election/index.md) — выбор координатора среди равных узлов.
- [Quorum](quorum/index.md) — кворумы чтения и записи.
- [Split-Brain](split-brain/index.md) — раскол кластера на изолированные части.
- [CRDT](crdt/index.md) — структуры данных, сходящиеся без координации.
- [Clock Synchronization](clock-synchronization/index.md) — время и порядок событий.
- [Distributed Transactions](distributed-transactions/index.md) — транзакции через несколько сервисов.
- [Coordination Services](coordination-services/index.md) — etcd, ZooKeeper, Consul.
- [Service Discovery](service-discovery/index.md) — как сервисы находят друг друга.
- [Gossip Protocols](gossip-protocols/index.md) — распространение состояния без координатора.

## Восемь заблуждений и что из них следует

| Заблуждение | Что делать |
|---|---|
| Сеть надёжна | [таймаут](../infrastructure/resilience/timeout-strategies/index.md) на каждый вызов, [повтор](../infrastructure/resilience/retry-patterns/index.md) только для идемпотентных операций |
| Задержка нулевая | не вызывать соседний сервис в цикле, а просить пачкой |
| Пропускная способность бесконечна | ограничивать размер ответа, не слать целый объект в каждом событии без нужды |
| Сеть безопасна | TLS и проверка вызывающего внутри периметра тоже |
| Топология не меняется | искать сервис по имени и переоткрывать соединения |
| Администратор один | договориться о версиях и сроках с владельцем чужого API |
| Передача ничего не стоит | считать сериализацию и трафик между зонами |
| Сеть однородна | не полагаться на особенности одного балансировщика или MTU |

## Где это в обычном стеке

| Система | Что решает | Чем |
|---|---|---|
| [PostgreSQL](../databases/relational/postgres/wal-and-replication/index.md) с Patroni | кто primary | lease в etcd, Consul или Kubernetes API |
| [Redis Sentinel и Cluster](../databases/nosql/key-value/redis/replication-and-cluster/index.md) | кто master | голосование; репликация асинхронная, запись может потеряться |
| [RabbitMQ, quorum queues](../infrastructure/message-queues/rabbitmq/queue-types/index.md) | сохранность сообщений | Raft на каждую очередь |
| [Elasticsearch](../databases/nosql/search/elasticsearch/cluster-and-operations/index.md) | кто master | голосование большинства master-узлов |
| [Kubernetes](../infrastructure/containerization/k8s/architecture/index.md) | состояние кластера, активный контроллер | etcd на Raft, объекты `Lease` |

## CAP и PACELC

При разрыве сети приходится выбирать: отказать части клиентов или ответить возможно устаревшим
([CAP](../databases/theory/cap-theorem/index.md)). PACELC добавляет вторую половину: без разрыва выбор тоже есть, между
задержкой и согласованностью. Синхронная реплика делает каждую запись медленнее, асинхронная отстаёт. Второй выбор
действует каждый день, первый — в аварию.

Два слова, которые путают:

- **Линеаризуемость** — про один объект и реальное время: запись завершилась, значит, её видят все.
- **Сериализуемость** — про транзакции: итог такой, будто они шли по одной. О реальном времени она ничего не обещает.

## См. также

- [Distributed Tracing](../infrastructure/observability/tracing/index.md) — путь запроса через сервисы.
