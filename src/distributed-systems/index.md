# Distributed Systems

Системы, где компоненты работают на разных узлах и общаются по сети. Сеть ненадёжна, узлы падают независимо, а единого
времени нет — поэтому центральные темы здесь про согласованность, координацию и устойчивость к частичным отказам.

## Разделы

- [Consistency](consistency/index.md) — модели согласованности: strong, causal, eventual.
- [Consensus](consensus/index.md) — согласованный выбор значения группой узлов (Paxos, Raft).
- [Leader Election](leader-election/index.md) — выбор координатора среди равных узлов.
- [Quorum](quorum/index.md) — кворумы чтения/записи и кворумные пересечения.
- [CRDT](crdt/index.md) — структуры данных, сходящиеся без координации.
- [Split-Brain](split-brain/index.md) — раскол кластера на изолированные части.
- [Clock Synchronization](clock-synchronization/index.md) — время и порядок событий (NTP, логические часы).
- [Distributed Transactions](distributed-transactions/index.md) — транзакции через несколько сервисов (2PC, Saga).
- [Coordination Services](coordination-services/index.md) — согласованные хранилища для конфигурации, локов и выбора
  лидера (etcd, ZooKeeper, Consul).
- [Service Discovery](service-discovery/index.md) — как сервисы находят друг друга: registry, client-/server-side.
- [Gossip Protocols](gossip-protocols/index.md) — эпидемическое распространение состояния по кластеру.

## Восемь заблуждений (fallacies)

- Сеть надёжна; задержка нулевая; пропускная способность бесконечна; сеть безопасна.
- Топология не меняется; администратор один; стоимость передачи нулевая; сеть однородна.
- Любой дизайн распределённой системы — это работа против этого списка, а не в его предположении.

## См. также

- [Distributed Tracing](../infrastructure/observability/tracing/index.md) — сквозная трассировка запросов через сервисы.
