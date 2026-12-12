# Domain Events

Immutable события, описывающие что-то значимое, что произошло в домене — факты в прошедшем времени («OrderPlaced»,
«PaymentCompleted»).

## Свойства

- First-class доменные понятия, названия из ubiquitous language, содержат относящиеся к событию данные.
- Генерируются aggregates при изменении состояния, публикуются после commit транзакции; публикация в брокер после
  commit не атомарна (dual write) — нужен transactional outbox.

## Зачем

- Decoupling: другие aggregates/контексты подписываются и реагируют.
- Eventual consistency между aggregates (`OrderPlaced` → уменьшить остаток), интеграция контекстов, audit trail.

## Эффект

- Делают систему reactive и явной в бизнес-процессах, дают temporal decoupling.
- Event store не требуют: хранение событий как источника состояния агрегата — уже event sourcing, отдельный механизм
  персистентности (см. [fundamentals/design-patterns/architectural/event-sourcing](../../../design-patterns/architectural/event-sourcing/index.md),
  [aggregates](../aggregates/index.md)).
