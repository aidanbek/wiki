# Hash Map (Hash Table)

Частный случай map: хэш-функция по ключу вычисляет индекс в массиве, где лежит значение.

![img.png](img.png)

## Свойства

- Доступ/вставка/удаление — O(1) в среднем, O(n) в худшем (много коллизий).

## Темы

- [**hash-functions**](hash-functions.md) — как считать индекс.
- [**collision-resolution**](collision-resolution.md) — что делать при коллизиях ([chaining](chaining.md),
  [open-addressing](open-addressing.md)).
- [**analysis**](analysis.md) — load factor и сложность.
