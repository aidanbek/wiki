# Replacement (Eviction)

Алгоритмы выбора записи на удаление при заполнении кэша — eviction policy.

## Зачем

- Кэш ограничен: при добавлении новой записи нужно освободить место.
- Цель — максимизировать hit rate, удаляя то, что вряд ли скоро понадобится.

## Выбор политики

- По характеру нагрузки: temporal locality → [LRU](lru/index.md), частота → [LFU](lfu/index.md), равномерный доступ →
  [Random](random/index.md)/[FIFO](fifo/index.md).
