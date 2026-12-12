# Load Shedding

Намеренный сброс/отклонение запросов при перегрузке — деградировавший сервис лучше упавшего.

## Стратегии

- Random drop (просто), priority-based (сохранить критичный трафик), adaptive (по latency/error rate), graceful
  degradation (урезать фичи, не доступность).
- Реализация на стороне перегруженного сервера: concurrency limit, лимит глубины очереди, отказ по времени в очереди
  (CoDel). [Rate limiting](../../../infrastructure/resilience/rate-limiting/index.md) (квота клиента) и
  [circuit breaker](../../../infrastructure/resilience/circuit-breaker/index.md) (защита вызывающего) — смежные, но
  другие механизмы.

## Поведение

- Ответ `503` + `Retry-After`; лучше, чем неограниченная очередь (растущая latency, OOM).
- Требует от клиентов корректных retry (exponential backoff); алерт на rejection rate (см. [backpressure](../backpressure/index.md)).
