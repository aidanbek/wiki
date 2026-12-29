# Database Theory

Фундаментальные понятия, определяющие гарантии БД: как ведут себя транзакции, что видят конкурентные операции и какие
компромиссы неизбежны в распределённых системах.

## Темы

- [ACID](acid/index.md) — атомарность, согласованность, изоляция, durability.
- [Transactions](transactions/index.md) — где провести границу, поведение при ошибке, когда одной базы мало.
- [Isolation Levels](isolation-level/index.md) — lost update и write skew в PostgreSQL и MySQL, что выбрать.
- [CAP Theorem](cap-theorem/index.md) — выбор между consistency и availability при сетевых разделах.
- [Normalization](normalization/index.md) — аномалии, нормальные формы, как поддерживать копии.

## Зачем это знать

- Осознанный выбор уровня изоляции и модели консистентности под конкретную задачу.
- Понимание trade-offs между корректностью, производительностью и доступностью (см. [scaling](../scaling/index.md)).

## См. также

- [Consistency](../../distributed-systems/consistency/index.md) — спектр гарантий от linearizable до eventual.
