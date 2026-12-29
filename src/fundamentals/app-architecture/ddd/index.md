# DDD (Domain-Driven Design)

Подход к разработке сложных систем через глубокое понимание домена и моделирование бизнес-логики (методология Eric
Evans).

## Подстраницы

- [Strategic Design](strategic-design/index.md) — subdomains, context mapping со всеми паттернами, пример
  карты контекстов, Event Storming.
- [Bounded Contexts](bounded-contexts/index.md) — граница модели и языка.
- [Tactical DDD на практике](tactical-in-practice/index.md) — правила агрегатов, сервисы, модули,
  Specification, пример на PHP 8, сосуществование с Active Record ORM.
- [Aggregates](aggregates/index.md) — граница согласованности и корень.
- [Entities & Value Objects](entities-value-objects/index.md) — идентичность против значения, хранение, UUID.
- [Domain Events](domain-events/index.md) — факты домена, доменные и интеграционные события.

## Ключевые идеи

- Ubiquitous Language — единый язык разработчиков и domain-экспертов; код отражает язык бизнеса.
- Фокус на core domain, rich domain model вместо anemic.

## Strategic patterns

- Bounded Contexts, context mapping — организация больших систем и границы (часто = границы микросервисов).

## Tactical patterns

- Entities, Value Objects, Aggregates, Domain Events, Repositories — моделирование внутри контекста.

## Когда оправдан

- Сложные домены с богатой бизнес-логикой; overkill для CRUD-приложений (см. [bounded-contexts](bounded-contexts/index.md), [aggregates](aggregates/index.md),
  [fundamentals/design-patterns/architectural/repository](../../design-patterns/architectural/repository/index.md)).
