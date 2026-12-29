# Architectural Patterns

Паттерны уровня приложения: как разделить приём запроса, логику и хранение. [GoF](../gof/index.md) — про несколько классов,
[App Architecture](../../app-architecture/index.md) — про систему целиком.

- [MVC](mvc/index.md) — серверный вариант, что куда класть в Laravel, ADR.
- [Паттерны приложения](application-patterns/index.md) — Transaction Script и Domain Model, Active Record и Data Mapper, Unit
  of Work, DTO.
- [Repository](repository/index.md) — интерфейс, контрактный тест, нужен ли поверх Eloquent.

Рядом:

- [CQRS](../../app-architecture/cqrs/index.md) и [Event Sourcing](../../app-architecture/event-sourcing/index.md)
- [Outbox](../../../distributed-systems/distributed-transactions/outbox/index.md) и
  [Saga](../../../distributed-systems/distributed-transactions/saga-pattern/index.md)
