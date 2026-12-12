# Exchanges и маршрутизация в RabbitMQ

В AMQP 0-9-1 producer никогда не пишет в очередь напрямую. Он публикует сообщение в exchange и указывает routing key,
а exchange по своим bindings решает, в какие очереди положить копию. Очередь, exchange и binding — три независимых
объекта, и почти все ошибки маршрутизации сводятся к тому, что один из них объявлен не так, как думает приложение.
Версионные оговорки ниже сверены с документацией RabbitMQ 4.4.

## Модель

- **Exchange** — точка входа: имя, тип, durable, auto-delete, аргументы. Сообщений не хранит.
- **Queue** — буфер с сообщениями: имя, durable, exclusive, auto-delete, аргументы (тип очереди, TTL, DLX и т. д.,
  см. [типы очередей](../queue-types/index.md)).
- **Binding** — правило «из exchange X в очередь Q (или в другой exchange) по ключу K». Ключ в binding называют
  binding key, ключ в сообщении — routing key.

Сообщение, подошедшее под несколько bindings одной очереди, попадает в неё один раз. Сообщение, не подошедшее ни под
один binding, по умолчанию молча отбрасывается — это главный источник «потерянных» событий
(см. [mandatory и alternate exchange](#сообщение-никуда-не-попало)).

## Типы exchange

| Тип | Правило | Routing key сообщения | Binding key | Попадёт? |
|---|---|---|---|---|
| direct | точное совпадение ключей | `order.paid` | `order.paid` | да |
| direct | | `order.paid` | `order` | нет |
| fanout | копия во все привязанные очереди, ключ игнорируется | любой | любой | да |
| topic | ключ делится по `.`; `*` — ровно одно слово, `#` — ноль и больше слов | `order.retail.paid` | `order.*.paid` | да |
| topic | | `order.paid` | `order.*.paid` | нет |
| topic | | `order` | `order.#` | да |
| topic | | `invoice.created` | `order.#` | нет |
| headers | сравнение заголовков сообщения с аргументами binding, routing key игнорируется | — | `x-match=all, type=pdf, lang=ru` | при совпадении обоих |

Для headers exchange аргумент binding `x-match` принимает `all` (должны совпасть все заголовки) или `any` (достаточно
одного); заголовки, начинающиеся с `x-`, при этом не сравниваются. Варианты `all-with-x` и `any-with-x` учитывают
и их.

Что выбирать:

- **direct** — команда или задача конкретному обработчику: один ключ — одна очередь.
- **topic** — события домена с иерархией в ключе (`<сущность>.<сегмент>.<событие>`); подписчик сам решает, какой срез
  ему нужен. Ключ `#` превращает topic в fanout, ключ без wildcards — в direct, поэтому topic — разумный выбор по
  умолчанию для событий.
- **fanout** — рассылка всем без фильтра (сброс кешей, широковещательные уведомления).
- **headers** — маршрутизация по нескольким независимым атрибутам, которые не укладываются в иерархию ключа. Нужен
  редко: в большинстве случаев достаточно topic.

Плагины добавляют и другие типы (consistent hashing, modulus hash, random) — их используют для шардирования потока
по нескольким очередям.

## Default exchange

В каждом virtual host есть заранее объявленный direct exchange с пустым именем. Любая очередь автоматически привязана
к нему с binding key, равным имени очереди. Поэтому публикация в exchange `""` с routing key `jobs` кладёт сообщение
прямо в очередь `jobs` — так устроены примеры «work queue» из руководств. Строить на нём собственную топологию
документация не советует: для неё объявляют отдельный exchange.

Кроме него в каждом vhost предобъявлены `amq.direct`, `amq.fanout`, `amq.topic`, `amq.match` (и `amq.headers`).

## Сообщение никуда не попало

Три механизма, от слабого к сильному:

1. Ничего не делать — сообщение отбрасывается, publisher confirm при этом приходит **положительный**: confirm означает
   «брокер взял на себя ответственность», а не «сообщение лежит в очереди».
2. Флаг `mandatory` при публикации — брокер вернёт сообщение методом `basic.return` (до `basic.ack`). Приложение
   обязано повесить обработчик возвратов, иначе возврат потеряется.
3. **Alternate exchange (AE)** — exchange, в который уходит всё, что исходный не смог маршрутизировать. Настраивается
   policy:

```bash
rabbitmqctl set_policy -p shop AE "^orders$" '{"alternate-exchange":"orders.unrouted"}' --apply-to exchanges
```

Сообщение, ушедшее через AE, считается маршрутизированным: `basic.return` для него уже не придёт. Если AE указан, но
не существует, брокер только пишет предупреждение в лог. AE удобен при миграции топологии и как постоянная «ловушка»
с алертом на ненулевую длину очереди.

## Типовые топологии

**Work queue.** Одна очередь, несколько одинаковых consumer'ов; сообщения делятся между ними по кругу с учётом
[prefetch](../reliability/index.md). Достаточно default exchange.

**Pub/sub.** Fanout exchange и по очереди на каждого подписчика. Каждый подписчик получает свою копию; внутри одного
подписчика несколько экземпляров читают одну очередь как work queue.

**Routing по событиям.** Topic exchange на домен, очередь на каждого потребителя, binding keys описывают подписку.
Ниже — такая топология в формате definitions: exchange `orders`, биллинг получает только оплаты, аудит — всё по
заказам, нераспознанное уходит через AE в `orders.unrouted`, отказы биллинга — в `orders.billing.dead`.

```json
{
  "vhosts": [{"name": "shop"}],
  "exchanges": [
    {"name": "orders", "vhost": "shop", "type": "topic", "durable": true, "auto_delete": false,
     "internal": false, "arguments": {"alternate-exchange": "orders.unrouted"}},
    {"name": "orders.unrouted", "vhost": "shop", "type": "fanout", "durable": true, "auto_delete": false,
     "internal": false, "arguments": {}},
    {"name": "orders.dlx", "vhost": "shop", "type": "direct", "durable": true, "auto_delete": false,
     "internal": false, "arguments": {}}
  ],
  "queues": [
    {"name": "orders.billing", "vhost": "shop", "durable": true, "auto_delete": false,
     "arguments": {"x-queue-type": "quorum", "x-delivery-limit": 5,
                   "x-dead-letter-exchange": "orders.dlx", "x-dead-letter-routing-key": "orders.billing"}},
    {"name": "orders.audit", "vhost": "shop", "durable": true, "auto_delete": false,
     "arguments": {"x-queue-type": "quorum"}},
    {"name": "orders.billing.dead", "vhost": "shop", "durable": true, "auto_delete": false,
     "arguments": {"x-queue-type": "quorum"}},
    {"name": "orders.unrouted", "vhost": "shop", "durable": true, "auto_delete": false,
     "arguments": {"x-queue-type": "quorum"}}
  ],
  "bindings": [
    {"source": "orders", "vhost": "shop", "destination": "orders.billing", "destination_type": "queue",
     "routing_key": "order.*.paid", "arguments": {}},
    {"source": "orders", "vhost": "shop", "destination": "orders.audit", "destination_type": "queue",
     "routing_key": "order.#", "arguments": {}},
    {"source": "orders.dlx", "vhost": "shop", "destination": "orders.billing.dead", "destination_type": "queue",
     "routing_key": "orders.billing", "arguments": {}},
    {"source": "orders.unrouted", "vhost": "shop", "destination": "orders.unrouted", "destination_type": "queue",
     "routing_key": "", "arguments": {}}
  ]
}
```

Загрузка и проверка:

```bash
rabbitmqctl import_definitions /path/to/definitions.json
rabbitmqctl list_bindings -p shop source_name destination_name routing_key
rabbitmqctl list_queues -p shop name type messages_ready
```

После публикации четырёх сообщений с ключами `order.retail.paid`, `order.retail.created`, `invoice.created` и `order`
в `orders.billing` окажется одно сообщение, в `orders.audit` — три, в `orders.unrouted` — одно (`invoice.created`).
Импорт definitions при старте узла настраивается ключами `definitions.import_backend = local_filesystem` и
`definitions.local.path`; он не перезаписывает то, что уже есть в брокере.

То же по одному объекту через `rabbitmqadmin` v2 (отдельный бинарник, синтаксис отличается от старого
Python-скрипта `rabbitmqadmin declare exchange name=...`):

```bash
rabbitmqadmin --vhost shop exchanges declare --name orders --type topic --durable true
rabbitmqadmin --vhost shop queues declare --name orders.billing --type quorum --durable true
rabbitmqadmin --vhost shop bindings declare --source orders --destination-type queue \
  --destination orders.billing --routing-key "order.*.paid"
```

## Кто объявляет топологию

- Приложение при старте (`exchange.declare`, `queue.declare`, `queue.bind`). Объявление идемпотентно, пока свойства
  совпадают; при расхождении (другой тип очереди, другой `x-`аргумент) брокер закрывает канал с
  `PRECONDITION_FAILED`. Отсюда правило: всё, что может меняться (TTL, лимиты, DLX), задавать policy, а не
  аргументами — см. [эксплуатацию](../operations/index.md).
- Definitions-файл или IaC — топология описана в одном месте, приложения только публикуют и читают. Удобнее, когда
  exchange общий для нескольких сервисов.

Смешивать подходы опасно: очередь, объявленная definitions как quorum, и приложение, объявляющее её как classic,
дадут ошибку канала при первом же деплое.

## Типичные ошибки

- Публикация в default exchange с именем очереди «для простоты» — подписать второго потребителя уже нельзя, не меняя
  publisher. Событиям нужен именованный exchange с первого дня.
- Опечатка в binding key (`order.*` вместо `order.#`): `*` не матчит ни ноль слов, ни два. Симптом — растёт
  `rabbitmq_global_messages_unroutable_dropped_total` или очередь AE.
- Очередь создаёт consumer при первом запуске, а publisher начал писать раньше — сообщения до первого старта
  потребителя потеряны. Лечится AE или объявлением топологии до деплоя.
- Exchange-to-exchange bindings (расширение RabbitMQ) в длинных цепочках: маршрутизация работает, но понять по
  `list_bindings`, почему сообщение попало в очередь, становится трудно.

## Источники

- [Exchanges — RabbitMQ 4.4](https://www.rabbitmq.com/docs/exchanges)
- [AMQP 0-9-1 Model Explained](https://www.rabbitmq.com/tutorials/amqp-concepts)
- [Alternate Exchanges](https://www.rabbitmq.com/docs/ae)
- [Publishers](https://www.rabbitmq.com/docs/publishers)
- [Command Line Tools: rabbitmqadmin v2](https://www.rabbitmq.com/docs/management-cli)
- [Schema Definition Export and Import](https://www.rabbitmq.com/docs/definitions)
- [Virtual Hosts](https://www.rabbitmq.com/docs/vhosts)
