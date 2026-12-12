# SRE Practices

Site Reliability Engineering — подход Google к эксплуатации: относиться к операциям как к software-задаче. Вместо
ручного тушения пожаров надёжность достигается инженерией и автоматизацией.

## Подстраницы

- [SLO и error budget](slo/index.md) — выбор SLI, формула и пример бюджета ошибок, error budget policy,
  multi-window multi-burn-rate алерты с правилами Prometheus, типичные ошибки.

## Ключевые понятия

- SLI (Service Level Indicator) — метрика поведения сервиса (latency, error rate, availability).
- SLO (Service Level Objective) — целевое значение SLI (например, 99.9% доступности).
- Error budget — допустимая доля сбоев в рамках SLO; пока бюджет есть, можно катить фичи, кончился — фокус на
  надёжность.
- Формулы, числовые примеры и алерты — на странице [SLO и error budget](slo/index.md).

## Принципы работы

- 50/50 rule — не более 50% времени на ops, остальное на инженерию.
- Сокращение toil — ручной повторяющейся рутины, которую стоит автоматизировать.
- Blameless [post-mortems](../incident-management/post-mortems/index.md) и
  [chaos engineering](../../infrastructure/resilience/chaos-engineering/index.md) — учиться на сбоях и проверять
  устойчивость намеренно.

## Метрики

- Toil percentage — какая доля времени уходит на рутину.
- MTTR — среднее время восстановления; MTTF — среднее время работы до отказа; MTBF — среднее время между отказами
  (MTBF = MTTF + MTTR).
- Качество поставки измеряют [DORA-метриками](../dora-metrics/index.md): change fail rate — доля
  развёртываний, потребовавших немедленного вмешательства, и failed deployment recovery time.

## См. также

- [DORA-метрики](../dora-metrics/index.md) — скорость и нестабильность поставки рядом с SLO.
- [Alerting](../../infrastructure/observability/alerting/index.md) — алерты по порогам и alert fatigue.
- [Percentiles](../../fundamentals/performance/percentiles/index.md) — перцентили для latency-метрик.
