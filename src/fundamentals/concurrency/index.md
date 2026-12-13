# Concurrency

Способность системы выполнять несколько задач одновременно или с перекрытием во времени. Даёт responsiveness, throughput
и утилизацию ресурсов, но добавляет сложность: race conditions, deadlocks, тяжёлую отладку.

## Concurrency vs Parallelism

- **Concurrency** — про структуру программы (несколько задач «в работе»), возможна на одном ядре через time-slicing.
- **Parallelism** — про фактическое одновременное выполнение, требует нескольких ядер.
- Concurrency про composition и coordination, parallelism про execution; можно иметь concurrency без parallelism (async
  на single thread), parallelism требует concurrency design.
- Concurrency для responsiveness и structure, parallelism для performance и throughput.

## Разделы

- [Concepts](concepts/index.md) — [threads vs processes](concepts/threads-vs-processes/index.md),
  [race conditions](concepts/race-conditions/index.md), [deadlocks](concepts/deadlocks/index.md),
  [atomic operations](concepts/atomic-operations/index.md).
- [Synchronization](synchronization/index.md) — [mutex](synchronization/mutex/index.md),
  [semaphore](synchronization/semaphore/index.md).
- [Patterns](patterns/index.md) — [producer-consumer](patterns/producer-consumer/index.md),
  [reader-writer](patterns/reader-writer/index.md), [thread pool](patterns/thread-pool/index.md).

Реализация в конкретном языке: [Concurrency в Go](../../languages/go/concurrency/index.md) — горутины, каналы,
`context`, утечки и race detector; [планировщик Go](../../languages/go/scheduler-and-memory/index.md).

## Различия между схожими концепциями

### Mutex vs Semaphore (оба блокировки)

Mutex binary (locked/unlocked), ownership (только владелец unlock), для mutual exclusion одного ресурса. Semaphore
counting (0 to N), no ownership (любой может signal), для ограничения N одновременных доступов. Mutex защищает
критическую секцию, semaphore контролирует пул ресурсов. Binary semaphore технически может заменить mutex, но семантика
другая - mutex для ownership, semaphore для signaling. Mutex проще и быстрее для exclusive access, semaphore для
resource counting.

### Semaphore vs Monitor (высокоуровневые конструкции)

Semaphore низкоуровневый примитив (count + wait/signal), требует дисциплины использования. Monitor высокоуровневая
конструкция (mutex + condition variables), встроенная в язык. Monitor автоматически захватывает lock при входе в
synchronized метод, condition variables для wait/notify. Semaphore гибче но опаснее (легко забыть signal), Monitor
безопаснее (automatic lock management). Java synchronized - monitor, C++ std::mutex + std::condition_variable - building
blocks для monitor.

### Race Condition vs Data Race

Data race - specific тип race condition: concurrent доступ к shared memory, хотя бы один write, без синхронизации. В
C и C++ это undefined behavior; в Java и Go поведение описано моделью памяти, но результат всё равно непредсказуем. Race condition шире - любая зависимость от timing, включая логические ошибки
даже при правильной синхронизации (например, check-then-act с lock, но logic gap). Data race всегда bug,
race condition может быть логической ошибкой при корректной синхронизации. Предотвращение data race - синхронизация всех
доступов, race condition - правильная логика.

### Deadlock vs Livelock vs Starvation

Deadlock - потоки заблокированы навсегда, ждут друг друга, no progress. Livelock - потоки активны, но не прогрессируют,
constantly reacting to each other (два человека в коридоре танцуют влево-вправо). Starvation - поток не получает доступ
к ресурсу длительное время из-за scheduling (низкий приоритет, unfair lock). Deadlock requires intervention (kill
thread, restart), livelock может resolved сам (randomized backoff), starvation resolved fair scheduling.

### Threads vs Async/Await (модели конкурентности)

Threads - OS-level, preemptive multitasking, параллельное выполнение на разных cores. Async/await - cooperative
multitasking: задача отдаёт управление на ожидании I/O и не занимает thread пока ждёт. Один поток - частный случай
(JavaScript, asyncio, PHP Fibers с event loop); в C#, Rust и Kotlin задачи выполняются на пуле потоков. Горутины Go -
третья модель: код пишется как синхронный, а планировщик раскладывает горутины по потокам ОС. Threads для CPU-bound work (
параллельные вычисления), async для I/O-bound (network, disk). Async scalable - тысячи connections без тысяч threads.
Threads context switching overhead, async function coloring problem. Threads проще модель (sync код), async сложнее (
callbacks/promises/await).

### Reader-Writer Lock vs Mutex

RWLock позволяет concurrent readers, mutex exclusive всегда. RWLock сложнее implementation (track readers count, writer
flag), mutex простой. RWLock overhead оправдан только при high read/write ratio и long critical sections. Mutex uniform
latency, RWLock variable (readers fast, writers slow). Используй mutex по умолчанию, RWLock для proven read-heavy
scenarios. RWLock может привести к writer starvation если continuous reader flow.

### Thread Pool vs Creating Threads On-Demand

Thread pool amortizes overhead, reuses threads, bounds parallelism. On-demand unbounded threads, creation/destruction
cost per task. Pool для short-lived tasks (latency critical), on-demand для long-lived/blocking (не хочешь занимать pool
thread). Pool configuration critical (size, queue, rejection policy), on-demand simple но опасен (thread explosion under
load). Pool standard для servers/async, on-demand legacy или специфичные cases.

### Producer-Consumer vs Pipeline

Producer-Consumer single stage (one producer set, one consumer set, one buffer). Pipeline multiple stages (output одного
stage - input следующего), chain of producer-consumers. Producer-Consumer для decoupling и buffering, Pipeline для
decomposition сложной обработки. Pipeline может иметь backpressure через bounded buffers на каждом stage.
Producer-Consumer проще, Pipeline powerful для stream processing.

### Atomic Operations vs Locks

Atomic operations lock-free (non-blocking, no mutex), hardware-level primitives. Locks блокируют thread при contention.
Atomic для simple operations (counter, flag, reference swap), locks для compound operations (multiple variables,
invariants). Atomic high-performance, lock-free guarantees (progress, no deadlock), но сложнее корректно использовать (
ABA problem, memory ordering). Locks easier correctness, worse performance. Atomic building blocks для lock-free data
structures, locks для general-purpose synchronization.

### Pessimistic vs Optimistic Locking

Pessimistic - захват lock до доступа к данным (assume conflict, prevent it). Optimistic - читай без lock, проверяй
версию перед записью, retry если changed. Pessimistic для high contention, гарантирует exclusive access. Optimistic для
low contention, higher throughput без блокировок. Pessimistic блокирует других писателей и блокирующие чтения; обычные чтения он блокирует не везде: в PostgreSQL (MVCC)
простой SELECT не ждёт строку, взятую через SELECT FOR UPDATE.
Databases: pessimistic locking (SELECT FOR UPDATE), optimistic (version column, CAS). Optimistic может иметь livelock
если continuous conflicts.

### Blocking vs Non-Blocking Algorithms

Blocking - thread может быть suspended пока ждёт (mutex, semaphore). Non-blocking - progress guarantee без suspension (
lock-free используют atomic CAS, retry loops). Wait-free strongest guarantee (bounded steps для любого thread),
lock-free weaker (system-wide progress, individual thread может starve), obstruction-free weakest (progress если runs
alone). Non-blocking для high-performance, real-time, но сложность implementation. Blocking проще, достаточно для
большинства cases.

### Коммуникация: Shared Memory vs Message Passing

Shared memory - threads читают/пишут общие переменные, требует синхронизацию. Message passing - изолированные компоненты
обмениваются сообщениями, no shared state. Shared memory low overhead, сложная синхронизация, tight coupling. Message
passing higher overhead (copying), простая модель (no locks), loose coupling. Shared memory для threads, message passing
для processes/actors/distributed. "Do not communicate by sharing memory; share memory by communicating" - Go philosophy.

### Когда что использовать

Mutex для simple критических секций, exclusive access. Semaphore для resource pools, limiting concurrency. RWLock для
read-heavy workloads (caches, configs). Atomic operations для counters, flags, lock-free где performance critical.
Thread pool для async task execution, bound parallelism. Producer-consumer для decoupling components, buffering. Избегай
shared mutable state когда возможно (immutability, message passing). Start simple (mutex), optimize если proven
bottleneck (RWLock, atomic, lock-free).

## Конкурентность на уровне данных

- [Блокировки PostgreSQL](../../databases/relational/postgres/locks/index.md) — `FOR UPDATE`, `SKIP LOCKED`, advisory
  locks, deadlock (`deadlock_timeout`, 40P01) и оптимистичная блокировка колонкой версии.
- [Уровни изоляции](../../databases/theory/isolation-level/index.md) — потерянное обновление и другие аномалии.
- [Idempotent Consumer](../../distributed-systems/distributed-transactions/idempotent-consumer/index.md) — повторная
  доставка сообщений как конкурентность между обработчиками очереди.
- [Tactical DDD на практике](../app-architecture/ddd/tactical-in-practice/index.md) — версия агрегата и реакция на
  конфликт на уровне application service.

## Links

- https://habr.com/ru/articles/957954/
