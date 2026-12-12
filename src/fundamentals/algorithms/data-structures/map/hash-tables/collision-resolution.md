# Collision Resolution (Разрешение коллизий)

Коллизия — когда два разных ключа дают один индекс. Неизбежна (принцип Дирихле), поэтому нужна стратегия разрешения.

## Два подхода

- **Chaining** — в корзине список всех элементов с этим индексом (см. [chaining](chaining.md)).
- **Open addressing** — при коллизии ищется другая свободная ячейка в самом массиве (см.
  [open-addressing](open-addressing.md)).

## Сравнение

- Chaining проще и выдерживает load factor > 1.
- Open addressing экономит память и cache-friendly, но резко деградирует у заполнения (см. [analysis](analysis.md)).
