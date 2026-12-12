# RabbitMQ

Многофункциональный брокер сообщений на протоколе AMQP 0-9-1; с версии 4.0 нативно поддерживает и AMQP 1.0 (это другой
протокол). Сильная сторона — гибкая маршрутизация: producer публикует в exchange, а тот по правилам раскладывает
сообщения по очередям. Даёт больше контроля, чем SQS, ценой эксплуатации.

## Подстраницы

- [Exchanges и маршрутизация](exchanges-and-routing/index.md) — модель exchange/queue/binding, типы exchange
  с примерами ключей, default и alternate exchange, типовые топологии и их объявление.
- [Типы очередей](queue-types/index.md) — classic, quorum, streams: гарантии, ограничения, аргументы объявления,
  изменения в 4.x.
- [Надёжная доставка](reliability/index.md) — publisher confirms, ack/nack/reject, prefetch, DLX, повторы
  с задержкой, poison messages, порядок сообщений, пример consumer'а на PHP.
- [Эксплуатация](operations/index.md) — что мониторить, метрики Prometheus и запросы PromQL, alarms, policies,
  аварийные сценарии и диагностика.

## Как работает

- Exchange маршрутизирует сообщения в очереди по типу: direct, topic, fanout, headers.
- Acknowledgments подтверждают обработку; неподтверждённое сообщение вернётся в очередь при закрытии
  канала/соединения или по `nack`/`reject` с `requeue=true`, а не само по себе.
- Поддерживает persistence, кластеризацию, приоритетные очереди, TTL сообщений; с 4.0 зеркалирование classic-очередей
  удалено, реплицируемый тип — quorum queues.
- Плагины расширяют функциональность, но плагин отложенной доставки (delayed-message-exchange) командой RabbitMQ больше
  не поддерживается (архивирован в сентябре 2026); замена — TTL + DLX, с 4.3 — нативная задержка повторов
  в quorum queues, с 4.4 — отложенные сообщения в них же.

## Когда использовать / подводные камни

- Подходит, когда нужна сложная маршрутизация, приоритеты и тонкий контроль над доставкой.
- Больше операционных забот, чем у managed SQS: кластер надо разворачивать и обслуживать самому.
- Classic- и quorum-очереди — не лог: реплея «с начала» в них нет — сообщение обработано и ушло. Реплей, как в Kafka,
  даёт только отдельный тип очереди — streams (с версии 3.9).
- Настройки по умолчанию — это at-most-once: без publisher confirms, manual ack и quorum-очередей сообщения теряются
  молча. Что именно включать — в [надёжной доставке](reliability/index.md) и
  [семантиках доставки](../../../distributed-systems/distributed-transactions/delivery-semantics/index.md).

## См. также

- [Transactional outbox](../../../distributed-systems/distributed-transactions/outbox/index.md) — как публиковать
  событие атомарно с записью в БД.
- [Idempotent consumer](../../../distributed-systems/distributed-transactions/idempotent-consumer/index.md) — как
  переживать повторные доставки.
- [Dead-letter queue](../../async-processing/patterns/dead-letter-queue/index.md) и
  [retry-mechanisms](../../async-processing/patterns/retry-mechanisms/index.md) — общие паттерны.
