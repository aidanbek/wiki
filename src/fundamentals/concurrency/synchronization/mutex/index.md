# Mutex (Mutual Exclusion)

Блокировка для эксклюзивного доступа: в каждый момент mutex владеет только один поток.

## Семантика

- Lock/unlock: поток захватывает mutex перед критической секцией и освобождает после.
- Другие потоки блокируются на `lock()`, пока владелец не сделает `unlock()`.
- Ownership: разблокировать может только владелец (в отличие от semaphore).

## Подводные камни

- Два состояния (locked/unlocked), как у binary semaphore, но с владельцем.
- Риск deadlock при неправильном порядке захвата нескольких mutex'ов (см. [concurrency/concepts/deadlocks](../../concepts/deadlocks/index.md)).

## См. также

- [Распределённые блокировки на Redis](../../../../databases/nosql/key-value/redis/distributed-locks/index.md) — мьютекс между узлами: lease с TTL вместо владения.
