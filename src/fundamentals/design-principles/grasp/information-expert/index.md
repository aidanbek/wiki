# Information Expert

Ответственность назначается классу, обладающему максимумом информации для её выполнения.

## Суть

- `Order` содержит список items и цены → `calculateTotal()` должен жить в `Order`, а не в `OrderManager`.
- Логика идёт туда, где данные.

## Зачем

- Минимизирует coupling, максимизирует cohesion, делает систему интуитивной.
- Фундаментальный принцип GRASP, из которого вытекают остальные (см.
  [grasp/low-coupling](../low-coupling/index.md), [grasp/high-cohesion](../high-cohesion/index.md)).
