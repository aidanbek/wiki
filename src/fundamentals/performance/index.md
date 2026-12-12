# Performance

Как система ведёт себя под нагрузкой: latency, throughput, утилизация ресурсов — и как это измерять и улучшать.

## Темы

- **Измерение** — [benchmarking](benchmarking/index.md), [percentiles](percentiles/index.md),
  [tail-latency](tail-latency/index.md).
- **Защита под нагрузкой** — [backpressure](backpressure/index.md), [load-shedding](load-shedding/index.md),
  [thundering-herd](thundering-herd/index.md).
- **Ресурсы** — [memory-management](memory-management/index.md), [profiling](profiling/index.md),
  [resource-optimization](resource-optimization/index.md).

## Принцип

- Сначала измерь, потом оптимизируй: профилирование до изменений, проверка регрессий в CI.

## См. также

- [databases/performance](../../databases/performance/index.md) — производительность на уровне БД и запросов.
- [infrastructure/resilience](../../infrastructure/resilience/index.md) — смежные паттерны устойчивости.
