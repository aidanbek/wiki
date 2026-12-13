# Isolation Levels

Определяют, какие эффекты конкурентных транзакций видны друг другу. Чем строже уровень, тем меньше аномалий, но ниже
конкурентность.

## Уровни (по возрастанию строгости)

- Read Uncommitted < Read Committed < Repeatable Read < Serializable.
- В PostgreSQL Read Uncommitted работает как Read Committed: dirty read невозможен ни на одном уровне.

## Аномалии и защита от них

- Dirty read: чтение незакоммиченных данных (запрещён начиная с Read Committed).
- Non-repeatable read: одна строка меняется между чтениями (запрещён с Repeatable Read).
- Phantom read: меняется набор строк по условию (по стандарту запрещён с Serializable; в PostgreSQL невозможен уже на
  Repeatable Read, потому что снимок берётся один раз на транзакцию).

## Практика

- Default часто Read Committed (Postgres) или Repeatable Read (MySQL InnoDB).
- Serializable самый строгий, но дороже (сериализационные конфликты, retry); реализация — MVCC (snapshot) или locking (
  см. [acid](../acid/index.md), [transactions](../transactions/index.md)).

## Аномалии за рамками стандарта

- Lost update: два read-modify-write затирают друг друга (классика `balance = balance - 100` без блокировки).
- Write skew: каждая транзакция видит валидный снимок, но вместе ломают инвариант (два врача снимают дежурство, когда нужен хотя бы один).
- Snapshot isolation (Postgres RR) ловит dirty/non-repeatable/phantom, но **не** write skew — нужен Serializable (SSI) либо явный `SELECT … FOR UPDATE`.

## Частые ошибки

- Считать уровни одинаковыми между СУБД: имя одно, поведение разное (Postgres RR = snapshot isolation; MySQL InnoDB RR использует next-key/gap-locks).
- Read-modify-write без `FOR UPDATE`/атомарного `UPDATE … SET x = x + …` → потерянное обновление.
- Поднимать уровень до Serializable «на всякий случай» без обработки retry на ошибку сериализации — приложение будет падать под нагрузкой.
- Полагаться на длинные транзакции для консистентности вместо узких границ и идемпотентных операций.

## См. также

- [PostgreSQL: MVCC](../../relational/postgres/mvcc/index.md) — как снимки и версии строк устроены физически.
- [PostgreSQL: блокировки](../../relational/postgres/locks/index.md) — `FOR UPDATE`, `SKIP LOCKED`, deadlock.
- [PostgreSQL: оптимистичная блокировка](../../relational/postgres/locks/index.md#Оптимистичная-блокировка) —
  колонка версии против `FOR UPDATE` и правило повтора по SQLSTATE `40001`/`40P01`.
- [PostgreSQL: savepoint и вложенные транзакции](../../relational/postgres/mvcc/index.md#savepoint-и-вложенные-транзакции)
  — цена подтранзакций и вложенный `DB::transaction` в Laravel.
