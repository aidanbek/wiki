# Protected Variations

Идентифицируй точки предсказуемой вариативности и оберни их стабильным интерфейсом.

## Суть

- Изменение формата хранения не должно влиять на бизнес-логику — Repository скрывает детали.
- Encapsulation на архитектурном уровне: публичный контракт стабилен, реализация варьируется.

## Зачем

- Обобщение Open/Closed и Information Hiding — универсальный механизм управления изменениями (см.
  [solid/open-closed](../../solid/open-closed/index.md), [grasp/indirection](../indirection/index.md)).
