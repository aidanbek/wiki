# App Architecture

Высокоуровневая организация системы: структура компонентов, их взаимодействие, границы и принципы композиции. Задаёт
модульность, масштабируемость, способ деплоя и то, как делятся работой команды.

## Что определяет архитектура

- Coupling между частями, границы изменений, deployment-модель, технологический стек, организацию команд.
- Оси выбора (не линейная эволюция — монолит часто оптимален): monolith ↔ modular monolith ↔ microservices;
  sync ↔ event-driven; centralized ↔ decentralized.

## Что в разделе

- Стили: Monolith, Modular Monolith, Microservices, Serverless, Event-Driven, Hexagonal (ports & adapters).
- Паттерны: CQRS — раздельные модели чтения и записи, Event Sourcing — состояние как лог событий (см.
  [cqrs](cqrs/index.md), [event-sourcing](event-sourcing/index.md)).
- Не стили: Strangler Fig — паттерн миграции, DDD — подход к моделированию.
- См. также: Service Mesh — инфраструктурный слой, страница в
  [infrastructure/networking/service-mesh](../../infrastructure/networking/service-mesh/index.md).

## Как выбирать

- Trade-off между complexity, flexibility, operational overhead и автономией команд.
- Silver bullet не существует — стиль подбирается под контекст (размер команды, домен, нагрузка) (см. [microservices](microservices/index.md),
  [monolith](monolith/index.md)).
- Выбор стиля стоит фиксировать в ADR (см.
  [engineering-practices/architecture-decisions](../../engineering-practices/architecture-decisions/index.md)).
- Изображать архитектуру — по уровням [C4](../../engineering-practices/c4-model/index.md); границы моделей и
  команд — [DDD Strategic Design](ddd/strategic-design/index.md).
