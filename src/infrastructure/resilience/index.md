# Resilience

Устойчивость системы к сбоям и перегрузке. Исходит из того, что зависимости рано или поздно откажут или затормозят, и
описывает, как локализовать ущерб, чтобы отказ одного компонента не превратился в каскадное падение всей системы.
Эта страница — навигация: от симптома к паттерну, порядок обёрток вокруг вызова и бюджет времени по цепочке.

Сверено с главой Google SRE Book «Handling Overload» (декабрь 2026); цифры и параметры взяты из подстраниц, где
указаны их источники. Код на странице не запускался.

## Паттерны

| Паттерн | Что делает | Где работает |
|---|---|---|
| [Timeout Strategies](timeout-strategies/index.md) | ограничивает время ожидания, передаёт дедлайн дальше | каждый исходящий вызов |
| [Retry Patterns](retry-patterns/index.md) | повторяет временные сбои с backoff и jitter | вызывающий, один уровень над зависимостью |
| [Circuit Breaker](circuit-breaker/index.md) | прекращает вызовы к устойчиво сбойной зависимости | вызывающий |
| [Fallback Patterns](fallback-patterns/index.md) | отдаёт запасной результат вместо ошибки | вызывающий |
| [Bulkhead](bulkhead/index.md) | изолирует пулы ресурсов под разные типы работы | пулы воркеров, соединений, поды |
| [Rate Limiting](rate-limiting/index.md) | ограничивает частоту запросов клиента | вход: Traefik, nginx, приложение |
| [Load Shedding](load-shedding/index.md) | отказывает лишним запросам при перегрузке сервера | вход и первый middleware |
| [Backpressure](backpressure/index.md) | тормозит producer'а, когда consumer не успевает | очереди, каналы, пулы |
| [Thundering Herd](thundering-herd/index.md) | разносит во времени синхронные всплески | кэш, повторы, старт подов, cron |
| [Chaos Engineering](chaos-engineering/index.md) | проверяет, что всё перечисленное работает | эксперименты на стенде и в проде |

## От симптома к паттерну

| Симптом | Вероятная причина | Паттерн | Страница |
|---|---|---|---|
| воркеры PHP-FPM заняты, все ждут одну зависимость | нет таймаута или он слишком велик | таймаут от p99.9 и бюджета | [Timeout Strategies](timeout-strategies/index.md) |
| клиент получил 504, а сервер продолжает работу | внешний таймаут меньше внутреннего | порядок таймаутов изнутри наружу | [Timeout Strategies](timeout-strategies/index.md) |
| редкие ошибки соединения при выкладке соседа | временный сбой | повтор с jitter | [Retry Patterns](retry-patterns/index.md) |
| нагрузка на сервис растёт кратно во время его сбоя | повторы на каждом уровне | один уровень повторяет, бюджет повторов | [Retry Patterns](retry-patterns/index.md) |
| зависимость лежит, а каждый запрос ждёт её таймаут | вызовы продолжаются | circuit breaker | [Circuit Breaker](circuit-breaker/index.md) |
| страница падает целиком из-за второстепенного блока | нет запасного варианта | fallback, деградация | [Fallback Patterns](fallback-patterns/index.md) |
| медленный отчёт занял все воркеры, легли остальные маршруты | общий пул | отдельные пулы, очереди, поды | [Bulkhead](bulkhead/index.md) |
| один клиент или бот съедает ёмкость | нет квоты | rate limiting | [Rate Limiting](rate-limiting/index.md) |
| при пике время ответа растёт у всех до таймаута | очередь без предела | отказ лишним, приоритеты | [Load Shedding](load-shedding/index.md) |
| очередь RabbitMQ растёт часами, затем memory alarm | consumer медленнее producer'а | prefetch, `max-length`, лимит частоты | [Backpressure](backpressure/index.md) |
| после восстановления зависимость ложится снова | синхронные повторы и переподключения | jitter, half-open, постепенный ввод | [Thundering Herd](thundering-herd/index.md) |
| после деплоя всплеск запросов в базу | холодный кэш, stampede | прогрев, SWR, блокировка | [Cache Stampede](../../fundamentals/caching/cache-stampede/index.md) |
| перезапуск всех подов при коротком сбое базы | liveness проверяет зависимость | пробы без общих зависимостей | [Pod Lifecycle](../containerization/k8s/pod-lifecycle/index.md) |
| p99 в разы выше p50 при здоровых репликах | хвост задержки отдельных реплик | hedged requests с бюджетом | [Thundering Herd](thundering-herd/index.md#hedged-requests) |
| никто не уверен, что fallback сработает | паттерны не проверялись | эксперимент с внесением сбоя | [Chaos Engineering](chaos-engineering/index.md) |

## Как они сочетаются вокруг вызова

Паттерны вокруг одного исходящего вызова вкладываются друг в друга, а не выполняются по очереди:

```text
fallback(
  retry с общим дедлайном и бюджетом(
    circuit breaker(
      bulkhead(
        таймаут попытки(вызов)))))
```

- **Таймаут попытки** — самый внутренний: ограничивает одно обращение.
- **Bulkhead** ограничивает, сколько вызовов к этой зависимости может быть одновременно.
- **Circuit breaker** считает ошибки всех вызовов, а не «включается после неудачных повторов». Когда он открыт,
  попытка завершается сразу, не занимая слот bulkhead и не дожидаясь таймаута.
- **Retry** снаружи breaker'а: каждая попытка проходит через него, и открытый breaker останавливает повторы.
  Общий дедлайн операции ограничивает сумму попыток и пауз.
- **Fallback** — самый внешний: срабатывает, когда всё внутри исчерпано.

Защита сервера от входящей нагрузки — rate limiting, load shedding, backpressure — стоит по другую сторону вызова и
в эту вложенность не входит. Все повторы безопасны только при идемпотентности (см.
[Idempotency](../../web-development/api-design/idempotency/index.md)).

## Бюджет дедлайна по цепочке

Отдельные таймауты не складываются в гарантию: три последовательных вызова по 2 секунды дают до 6 секунд. Бюджет
считают от дедлайна входящего запроса и раздают вниз по цепочке. Пример для страницы корзины с целью 2 секунды:

| Шаг | Отведено | Остаток |
|---|---|---|
| дедлайн запроса в `main-backend` | 2000 мс | 2000 мс |
| запросы в PostgreSQL | 300 мс | 1700 мс |
| вызов `oms`, первая попытка | 600 мс | 1100 мс |
| пауза перед повтором, full jitter | до 100 мс | 1000 мс |
| вызов `oms`, вторая попытка | 600 мс | 400 мс |
| сборка ответа и резерв | 400 мс | 0 |

Правило для каждого исходящего вызова: `таймаут = min(таймаут зависимости, остаток дедлайна − резерв)`; если остаток
меньше резерва, вызов не делают. Внешние предохранители (`max_execution_time`, `request_terminate_timeout`,
`fastcgi_read_timeout`, таймауты Traefik) стоят выше бюджета и рассчитаны на самый долгий маршрут пула. Полный
расчёт, передача остатка заголовком и реализация на Go и PHP — в
[Timeout Strategies](timeout-strategies/index.md#Бюджет-дедлайна-по-цепочке).

## Деградация по приоритетам

При частичном отказе или перегрузке система не обязана выбирать между «работает всё» и «не работает ничего».
Функции делят по критичности и отключают снизу вверх:

| Уровень | Пример | При перегрузке или сбое |
|---|---|---|
| критичный | оформление заказа, оплата | защищается до последнего: отдельный пул, высший порог сброса |
| основной | каталог, карточка товара, корзина | работает, второстепенные блоки отключаются |
| второстепенный | рекомендации, отзывы, счётчики просмотров | fallback на кэш или пустой блок |
| фоновый | выгрузки, отчёты, предзагрузка | откладывается или сбрасывается первым |

Механизмы: отдельные пулы и Deployment для критичного ([Bulkhead](bulkhead/index.md)), пределы по маршрутам и
приоритету запроса ([Load Shedding](load-shedding/index.md#Кого-сбрасывать-приоритеты)), запасные ответы
([Fallback Patterns](fallback-patterns/index.md)), флаги для ручного отключения функций
([feature flags](../../tools-and-setup/configuration-management/feature-flags/index.md)). Список того, что
отключается при деградации, составляют заранее: во время инцидента на это нет времени.

## Уровни, на которых всё это живёт

| Уровень | Что настраивается |
|---|---|
| Traefik | `retry`, `rateLimit`, `inFlightReq`, `circuitBreaker`, таймауты entrypoint и `serversTransport` |
| nginx | `proxy_next_upstream`, `limit_req`, `limit_conn`, `max_conns`, таймауты `proxy_*` и `fastcgi_*` |
| PHP-FPM | `pm.max_children`, `listen.backlog`, `request_terminate_timeout` |
| Laravel | `Http::timeout()`, `Http::retry()`, ограничение частоты в заданиях, `Cache::flexible` |
| Go | `context` с дедлайном, `http.Client.Timeout`, семафоры, failsafe-go |
| PostgreSQL | `statement_timeout`, `lock_timeout`, `idle_in_transaction_session_timeout` на роль |
| RabbitMQ | prefetch, publisher confirms, `max-length` и `overflow`, DLX |
| Kubernetes | пробы, `maxSurge`, `PodDisruptionBudget`, лимиты ресурсов |

## См. также

- [PHP Runtime](../../languages/php/runtime/index.md) — таймауты и пул воркеров PHP-FPM.
- [Надёжная доставка в RabbitMQ](../message-queues/rabbitmq/reliability/index.md) — повторы и бюджет в очередях.
- [Pod Lifecycle](../containerization/k8s/pod-lifecycle/index.md) — пробы и завершение подов.
- [Cache Stampede](../../fundamentals/caching/cache-stampede/index.md) — наплыв на истёкший ключ.
- [Tail latency](../../fundamentals/performance/tail-latency/index.md) и
  [Percentiles](../../fundamentals/performance/percentiles/index.md) — измерение задержки, от которой считаются
  таймауты.
- [Testing in Production](../../testing/testing-in-production/index.md) — канареечный анализ и синтетический
  мониторинг.

## Источники

- [Google SRE Book: Addressing Cascading Failures](https://sre.google/sre-book/addressing-cascading-failures/)
- [Google SRE Book: Handling Overload](https://sre.google/sre-book/handling-overload/)
- [Amazon Builders' Library: Timeouts, retries, and backoff with jitter](https://builder.aws.com/content/3EumjoZascWd1oZiEgL8ORlv3qE/timeouts-retries-and-backoff-with-jitter)
