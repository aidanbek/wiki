# Singleton

Гарантирует единственный экземпляр класса и глобальную точку доступа к нему.

## Структура

- Private constructor + статический `getInstance()`, возвращающий общий экземпляр.
- В многопоточной среде нужна потокобезопасная инициализация (double-checked locking, eager init).

## Когда применяют

- Логгер, конфигурация, connection pool — координация через единую точку.

## Почему часто антипаттерн

- Глобальное состояние, скрытые зависимости (не видны в сигнатуре), сложность тестирования (нельзя подменить).
- Предпочтительнее DI-контейнер, управляющий единственностью через lifetime, а не ручной Singleton (см.
  [service-container](../../../dependency-management/service-container/index.md), [dependency-injection](../../../dependency-management/dependency-injection/index.md)).
- Тот же разбор в контексте других порождающих паттернов — в [creational](../index.md).
