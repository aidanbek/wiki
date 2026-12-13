# Rate Limiting

Ограничение частоты запросов на клиента/IP/пользователя. Защищает бэкенд от перегрузки и злоупотреблений, обеспечивает
честное распределение ресурсов.

## Алгоритмы

- Token bucket — допускает всплески (bursts) в пределах накопленных токенов.
- Leaky bucket — сглаживает поток до ровной скорости.
- Fixed window — просто, но проблемы на границах окна.
- Sliding window — точнее, но сложнее в реализации.

## Поведение и реализация

- Ответ при превышении: `429 Too Many Requests` + заголовок `Retry-After`.
- Tiered limits — разные лимиты для free/paid планов.
- Distributed rate limiting через общие счётчики (Redis).

## Эксплуатация

- Мониторинг попаданий в лимит: рост легитимных пользователей vs атака.
- Публиковать лимиты в документации, давать понятные сообщения об ошибке.

## См. также

- [Rate limiting в resilience](../../../infrastructure/resilience/rate-limiting/index.md) — тот же механизм как защита
  бэкенда от перегрузки.
- [Rate limiter (case study)](../../../system-design/case-studies/rate-limiter/index.md) — распределённый дизайн сервиса
  лимитов.
- [Redis: команды и атомарность](../../../databases/nosql/key-value/redis/commands-and-atomicity/index.md) — реализация счётчиков лимита на Redis.
