# Hexagonal Architecture (Ports & Adapters)

Организация кода, где бизнес-логика изолирована от внешнего мира через ports (интерфейсы) и adapters (реализации).
Паттерн Alistair Cockburn.

## Идея

- Core domain в центре, не зависит от UI, БД, фреймворков.
- Driving (primary) ports — API ядра, через который его вызывают внешние акторы; их adapters — HTTP-контроллер, CLI,
  consumer очереди, тест.
- Driven (secondary) ports описывают, что нужно ядру (`IRepository`, `IEmailService`); adapters реализуют под
  конкретную технологию (`PostgresRepository`, `SendGridAdapter`).
- Dependency Inversion: ядро определяет интерфейсы, инфраструктура реализует driven ports и вызывает driving ports.

## Плюсы

- Тестируемость (mock-адаптеры), гибкость (замена БД/UI без изменения ядра), чистое разделение concerns.

## Trade-offs

- Больше кода (интерфейсы, адаптеры) ради долгосрочной maintainability.
- Родственники: Clean и Onion Architecture, сравнение и проверка зависимостей — в
  [Layered, Onion, Clean и Vertical Slice](../layered-clean-onion/index.md) (см. также
  [fundamentals/design-patterns/dependency-management/inversion-of-control](../../design-patterns/dependency-management/inversion-of-control/index.md)).
