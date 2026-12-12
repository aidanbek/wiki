# App Architecture

Высокоуровневая организация системы: структура компонентов, их взаимодействие, границы и принципы композиции. Задаёт
модульность, масштабируемость, способ деплоя и то, как делятся работой команды.

## Что определяет архитектура

- Coupling между частями, границы изменений, deployment-модель, технологический стек, организацию команд.
- Оси выбора (не линейная эволюция — монолит часто оптимален): monolith ↔ modular monolith ↔ microservices;
  sync ↔ event-driven; centralized ↔ decentralized.

## Что в разделе

- Стили: Monolith, Modular Monolith, Microservices, Serverless, Event-Driven, Hexagonal (ports & adapters).
- Не стили: Service Mesh — инфраструктурный слой, Strangler Fig — паттерн миграции, DDD — подход к моделированию.

## Как выбирать

- Trade-off между complexity, flexibility, operational overhead и автономией команд.
- Silver bullet не существует — стиль подбирается под контекст (размер команды, домен, нагрузка) (см. [microservices](microservices/index.md),
  [monolith](monolith/index.md)).
- Выбор стиля стоит фиксировать в ADR (см.
  [operational-excellence/architecture-decisions](../../operational-excellence/architecture-decisions/index.md)).
