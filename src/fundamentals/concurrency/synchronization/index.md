# Synchronization

Механизмы координации доступа потоков к shared resources — защита от race conditions и порчи данных.

## Зачем

- Без синхронизации concurrent доступ к памяти даёт data corruption, lost updates, inconsistent state.
- Баланс между корректностью (защита данных) и performance (минимум блокировок).

## Примитивы

- Locks, semaphores, monitors, atomic operations — разные уровни гранулярности и гарантий.
- Страницы: [mutex](mutex/index.md), [semaphore](semaphore/index.md); в соседних разделах —
  [reader-writer lock](../patterns/reader-writer/index.md) и
  [atomic operations](../concepts/atomic-operations/index.md).

## См. также

- [Распределённые блокировки на Redis](../../../databases/nosql/key-value/redis/distributed-locks/index.md) — блокировка между процессами и узлами, lease и fencing token.
