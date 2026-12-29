# Coordination Services

Небольшие строго согласованные хранилища (на консенсусе — Raft/ZAB), которые держат критичные метаданные кластера, а не
пользовательские данные. На них строят конфигурацию, распределённые блокировки, выбор лидера и membership;
[service discovery](../service-discovery/index.md) — одно из применений. Рецепты блокировок: на страницах
[ZooKeeper](zookeeper/index.md) и [etcd](etcd/index.md), сравнение способов — в [Leader Election](../leader-election/index.md).

## Подразделы

- [etcd](etcd/index.md) — KV-стор на Raft с watch, lease/TTL и транзакциями; хранилище состояния Kubernetes.
- [ZooKeeper](zookeeper/index.md) — иерархия znode-ов на ZAB; зрелый координатор из экосистемы Hadoop.
- [Consul](consul/index.md) — service discovery, health checks, KV-стор и service mesh в одном продукте.

## Как выбирать

- Нужен только KV-стор, особенно для Kubernetes, — etcd.
- Нужен один инструмент сразу для discovery, конфигурации и mesh, multi-DC или гетерогенная среда (VM + контейнеры) —
  Consul; учитывать лицензию BSL 1.1.
- ZooKeeper — зрелый и стабильный, но сложнее в эксплуатации; в новых системах его часто заменяют на etcd или Consul.
- Во всех трёх — кворум: нечётное число узлов, объём данных небольшой (см. [consensus](../consensus/index.md),
  [quorum](../quorum/index.md)).
