# App Architecture

Высокоуровневая организация системы: структура компонентов, их взаимодействие, границы и принципы композиции. Задаёт
модульность, масштабируемость, способ деплоя и то, как делятся работой команды.

## Что определяет архитектура

- Coupling между частями, границы изменений, deployment-модель, технологический стек, организацию команд.
- Оси выбора (не линейная эволюция — монолит часто оптимален): monolith ↔ modular monolith ↔ microservices;
  sync ↔ event-driven; centralized ↔ decentralized.

## Что в разделе

| Вопрос | Страницы |
|---|---|
| Сколько единиц деплоя | [Monolith](monolith/index.md), [Modular Monolith](modular-monolith/index.md), [Microservices](microservices/index.md), [Serverless](serverless/index.md) |
| Как разложить код внутри | [Layered, Onion, Clean, Vertical Slice](layered-clean-onion/index.md), [Hexagonal](hexagonal/index.md) |
| Как части общаются | [Event-Driven](event-driven/index.md) |
| Как хранить и читать состояние | [CQRS](cqrs/index.md), [Event Sourcing](event-sourcing/index.md) |
| Где провести границы | [DDD](ddd/index.md) |
| Как перейти от старого к новому | [Strangler Fig](strangler-fig-pattern/index.md) |
| Как выбирать | [Характеристики и компромиссы](architecture-characteristics/index.md) |

Вопросы независимы: модульный монолит может быть событийным, а внутри одного модуля — Hexagonal.
[Service Mesh](../../infrastructure/networking/service-mesh/index.md) — слой инфраструктуры, а не стиль приложения.

## Как выбирать

1. Назвать три главные [характеристики](architecture-characteristics/index.md) и числа к ним.
2. Найти [границы](ddd/strategic-design/index.md) по языку и командам.
3. Начать с одного процесса с модулями. Отдельный сервис обосновать причиной, которую внутри процесса не убрать.
4. Сложную структуру кода применять там, где сложны правила, а не везде.
5. Записать решение и его цену в [ADR](../../engineering-practices/architecture-decisions/index.md), показать схему по
   [C4](../../engineering-practices/c4-model/index.md).
6. Поставить автоматическую проверку, которая заметит, что решение нарушено.
