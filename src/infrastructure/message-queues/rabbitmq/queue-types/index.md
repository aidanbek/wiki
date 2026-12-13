# Типы очередей RabbitMQ: classic, quorum, streams

Тип очереди задаётся при объявлении аргументом `x-queue-type` и после этого не меняется: ни policy, ни повторным
объявлением. Миграция между типами — это новая очередь и переключение publisher'ов и consumer'ов. Поэтому выбор типа —
решение на этапе проектирования, а не настройка. Страница сверена с документацией RabbitMQ 4.4.

## Коротко

| | Classic | Quorum | Stream |
|---|---|---|---|
| Репликация | нет (с 4.0) | Raft, по умолчанию 3 члена | да, лог с репликами |
| Durable | по выбору | всегда | всегда |
| Потребление | сообщение удаляется после ack | сообщение удаляется после ack | не удаляется, читается с offset |
| Exclusive, server-named, временные | да | нет | нет |
| Poison messages (delivery limit) | нет | да, лимит 20 по умолчанию с 4.0 | нет |
| DLX | at-most-once | at-most-once и at-least-once | нет |
| Приоритеты сообщений | `x-max-priority` | 32 уровня, всегда включены (с 4.3) | нет |
| TTL сообщений | да | да | нет, вместо него retention |
| Delivery acknowledgement timeout | нет (с 4.3) | да, 30 минут по умолчанию | — |
| Global QoS | deprecated (с 4.3) | ошибка канала | ошибка канала |

Правило выбора: данные, которые нельзя терять, — **quorum**; временные и эксклюзивные очереди (ответы RPC, подписки
на время жизни соединения) — **classic**; нужен повторный просмотр истории или большой fan-out на много читателей —
**stream**.

## Classic

Нереплицируемая очередь на одном узле. Зеркалирование classic-очередей (`ha-mode` и прочие policy-ключи) удалено
в 4.0, реализация хранения — только версия 2 (CQv2), первая версия с 4.0 не поддерживается.

- Сообщение пишется на диск, если и очередь durable, и сообщение persistent (`delivery_mode=2`); короткая очередь может
  держать в памяти до 2048 сообщений.
- Узел с очередью недоступен — очередь недоступна; диск узла потерян — сообщения потеряны.
- Единственный тип, где есть exclusive-очереди и exclusive consumers.
- С 4.3 объявление transient (не durable) и не exclusive очереди по умолчанию запрещено; вернуть можно ключом
  `deprecated_features.permit.transient_nonexcl_queues` в `rabbitmq.conf`.
- Защиты от poison message нет: сообщение, которое consumer возвращает с `requeue=true`, будет ходить по кругу вечно.

Когда брать: данные, потеря которых не страшна (их можно пересоздать), временные очереди под конкретное соединение,
нагрузочные сценарии, где важнее скорость, чем сохранность.

**Lazy-режим.** До 3.12 classic-очередь можно было перевести в режим `lazy` (аргумент `x-queue-mode=lazy` или
policy-ключ `queue-mode`): сообщения сразу уходили на диск и в память поднимались только к моменту выдачи. Так
защищали узел от memory alarm на длинных очередях ценой пропускной способности. С 3.12 отдельного режима нет:
classic-очередь всегда работает похоже на прежний lazy — сообщения пишутся на диск с небольшой задержкой, в памяти
остаётся малая часть для быстрой выдачи, — а настройка игнорируется. В документации 4.x страница о lazy-очередях
оставлена как историческая справка. Что это значит на практике:

- `x-queue-mode` и `queue-mode` в старых объявлениях и policy — мёртвая настройка: её убирают при ближайшей правке,
  а не чинят.
- Совет «включи lazy, чтобы очередь не съела память» из статей времён 3.x неприменим. Длину очереди ограничивают
  `max-length` и TTL, память узла — watermark'ом (см. [эксплуатацию](../operations/index.md)).
- У quorum-очередей и streams такого режима не было: они хранят сообщения на диске по построению.

## Quorum

Реплицируемая очередь на Raft: запись подтверждается, когда её приняло большинство членов.

- Подтверждённое (publisher confirm) сообщение не теряется, пока не потеряно безвозвратно большинство узлов очереди.
  Про неподтверждённые гарантий нет — без confirms quorum-очередь не даёт надёжности
  (см. [надёжность доставки](../reliability/index.md)).
- 3 члена переживают отказ одного узла, 5 — двух, 7 — трёх. Больше 7 документация не рекомендует, а после 5
  производительность уже падает. Членов должно быть нечётное число.
- Потеряно большинство — очередь останавливается (и на запись, и на чтение), пока кворум не вернётся: consistency
  важнее availability. Если кворум не восстановить, очередь придётся удалить принудительно и создать заново.
- Сообщения всегда персистентны, независимо от `delivery_mode`.
- **Delivery limit**: с 4.0 по умолчанию 20; сверх лимита сообщение удаляется или уходит в DLX, если он настроен.
  Отключить можно `x-delivery-limit=-1`, но это возвращает вечные циклы.
- Не поддерживается: exclusive, non-durable, server-named, global QoS, overflow `reject-publish-dlx`. Queue TTL
  (`x-expires`) работает частично — повторное объявление не продлевает срок жизни.
- С 4.3 — нативная задержка повторов (delayed retry), с 4.4 — отложенные сообщения по заголовку
  `x-opt-delivery-time`; обе возможности описаны в [схемах повторов](../reliability/index.md).

Аргументы объявления:

| Аргумент | Policy-ключ | Смысл |
|---|---|---|
| `x-queue-type=quorum` | нет, только аргумент | тип очереди |
| `x-quorum-initial-group-size` | — | число членов при создании, по умолчанию 3 |
| `x-delivery-limit` | `delivery-limit` | лимит неудачных доставок |
| `x-dead-letter-exchange`, `x-dead-letter-routing-key` | `dead-letter-exchange`, `dead-letter-routing-key` | DLX |
| — | `dead-letter-strategy` | `at-most-once` (по умолчанию) или `at-least-once` |
| `x-max-length`, `x-max-length-bytes`, `x-overflow` | `max-length`, `max-length-bytes`, `overflow` | лимит длины |
| `x-message-ttl` | `message-ttl` | TTL сообщений, мс |
| `x-single-active-consumer` | нет, только аргумент | один активный consumer |
| `x-consumer-timeout` | `consumer-timeout` | таймаут подтверждения, мс |
| `x-delayed-retry-type`, `-min`, `-max` | `delayed-retry-type`, `-min`, `-max` | задержка повторов (4.3+) |

Обслуживание состава:

```bash
rabbitmq-queues quorum_status -p shop orders.billing
rabbitmq-queues add_member -p shop orders.billing rabbit@node-4
rabbitmq-queues delete_member -p shop orders.billing rabbit@node-1
rabbitmq-queues grow rabbit@node-4 all
rabbitmq-queues rebalance quorum
```

`quorum_status` показывает по каждому узлу роль (leader/follower), `Last Log Index`, `Commit Index` и `Term`.
Отставание `Commit Index` у follower'а или отсутствие узла в таблице — повод разбираться до того, как откажет
следующий узел.

## Streams

Append-only лог с репликацией. Чтение не удаляет записи: каждый consumer хранит свой offset и может перечитать
историю, а данные живут столько, сколько задано retention.

- Объявление: `x-queue-type=stream`; retention — `x-max-length-bytes` и/или `x-max-age` (`7D`, `12h`), размер сегмента
  — `x-stream-max-segment-size-bytes` (по умолчанию 500 000 000 байт). Без retention stream растёт без ограничений.
- Retention работает по сегментам: удаляется сегмент целиком, и хотя бы один сегмент остаётся всегда. Точной границы
  «ровно 7 дней» не будет.
- Через AMQP 0-9-1 читать можно, но prefetch обязателен, auto-ack нельзя, а стартовая позиция задаётся аргументом
  consumer'а `x-stream-offset`: `first`, `last`, `next` (по умолчанию), номер offset, timestamp или интервал.
  Полная скорость и возможности (super streams, single active consumer) — только через родной stream-протокол.
- Нет DLX, per-message TTL, приоритетов, лимита длины в сообщениях и защиты от poison messages.
- Confirm выдаётся после записи на кворум реплик, но явного fsync нет: при аварийном падении узла данные на нём могут
  быть потеряны, сохранность обеспечивают остальные реплики.
- Super streams (с 3.11) — партиционирование одного логического stream на несколько; документация советует
  прибегать к ним, только когда одиночный stream упёрся в предел.

Когда брать: много независимых читателей одного потока (каждой очереди свой binding не нужен), повторная обработка
истории, большие backlog'и. Когда не брать: обычная очередь задач с ретраями и DLQ — это quorum.

## Тип по умолчанию

Без `x-queue-type` создаётся очередь типа по умолчанию для virtual host; исходно это classic. Изменить можно на
уровне vhost или узла:

```bash
rabbitmqctl add_vhost shop --default-queue-type quorum
rabbitmqctl update_vhost_metadata shop --default-queue-type quorum
```

```ini
default_queue_type = quorum
```

Настройка vhost сильнее настройки узла. Она влияет только на новые объявления: существующие очереди тип не меняют.
Приложение, которое объявляет очередь с `exclusive=true` или `durable=false`, при quorum по умолчанию получит ошибку
— такие объявления должны явно указывать `x-queue-type=classic`.

## Что изменилось в 4.x

- **4.0** — удалено зеркалирование classic-очередей; CQv1 не поддерживается; delivery limit quorum-очередей по
  умолчанию 20; нативный AMQP 1.0.
- **4.3** — quorum: строгие приоритеты на 32 уровня (раньше было два внутренних уровня с соотношением 2:1), лимит
  считается по `delivery-count` (обычный `basic.nack` с requeue его больше не увеличивает, `basic.reject` и обрыв
  соединения — увеличивают), заголовки `x-delivery-count` и `x-acquired-count`, delayed retry. Global QoS
  и transient non-exclusive очереди объявлены deprecated и выключены по умолчанию. Таймаут подтверждения доставки
  остался только у quorum-очередей. Khepri — единственное хранилище метаданных.
- **4.4** — отложенные сообщения в quorum-очередях (`x-opt-delivery-time`); новый формат файлов хранилища
  classic-очередей, после появления которых откат на 4.3 невозможен.

## Источники

- [Quorum Queues — RabbitMQ 4.4](https://www.rabbitmq.com/docs/quorum-queues)
- [Classic Queues](https://www.rabbitmq.com/docs/classic-queues)
- [Lazy Queues](https://www.rabbitmq.com/docs/lazy-queues) — историческая справка
- [Streams and Super Streams](https://www.rabbitmq.com/docs/streams)
- [Queues](https://www.rabbitmq.com/docs/queues)
- [Virtual Hosts](https://www.rabbitmq.com/docs/vhosts)
- [Consumers](https://www.rabbitmq.com/docs/consumers)
- [Metadata store](https://www.rabbitmq.com/docs/metadata-store)
