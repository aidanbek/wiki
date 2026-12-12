# Load Testing

Симуляция высокой нагрузки для оценки производительности, стабильности и масштабируемости. Цель — узнать, как система
ведёт себя под нагрузкой, до того как это узнают пользователи в production.

## Виды

- Load — ожидаемый трафик.
- Stress — поиск точки отказа (breaking point).
- Spike — внезапный резкий всплеск.
- Soak — длительная нагрузка часами/днями (ловит утечки памяти).

## Метрики

- Throughput (requests/sec), error rate, resource utilization.
- Response time по перцентилям: p50, p95, p99 (хвост важнее среднего).

## На практике

- Инструменты: JMeter, Gatling, Locust, k6.
- Находит bottlenecks (CPU, память, connection pool БД) и пределы capacity.
- Запуск перед релизами и после изменений инфраструктуры; результаты питают решения по scaling и SLO.

## См. также

- [Benchmarking](../../fundamentals/performance/benchmarking/index.md) — методология измерения производительности.
- [Percentiles](../../fundamentals/performance/percentiles/index.md) — почему смотрят p95/p99, а не среднее.
