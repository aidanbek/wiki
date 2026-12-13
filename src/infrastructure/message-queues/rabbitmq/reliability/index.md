# Надёжная доставка в RabbitMQ

RabbitMQ не теряет сообщение только на тех участках, где кто-то явно подтверждает его получение: publisher ждёт
confirm от брокера, брокер ждёт ack от consumer'а. Всё, что настроено «по умолчанию», — это at-most-once. Ниже — какие
ручки превращают цепочку в at-least-once, чем за это платят и что делать с сообщениями, которые обработать не удаётся.
Общая картина гарантий — в
[семантиках доставки](../../../../distributed-systems/distributed-transactions/delivery-semantics/index.md).
Версионные детали сверены с документацией RabbitMQ 4.4.

## Сторона publisher'а

**Publisher confirms.** Канал переводится в режим подтверждений (`confirm.select`), после чего брокер на каждое
опубликованное сообщение присылает `basic.ack` с порядковым номером (возможно, с `multiple=true` — сразу на пачку).

- Для persistent-сообщения в durable-очереди confirm приходит после записи на диск, для quorum-очереди — после того,
  как запись приняло большинство реплик.
- Запись на диск идёт пачками, поэтому под нагрузкой задержка confirm доходит до нескольких сотен миллисекунд.
  Ждать confirm на каждое сообщение синхронно — антипаттерн с кратным падением throughput; рабочие варианты —
  асинхронная обработка подтверждений или публикация пачкой с ожиданием в конце.
- `basic.nack` от брокера приходит при внутренней ошибке процесса очереди, а также когда очередь с лимитом длины
  настроена на `overflow=reject-publish`. Сообщение нужно опубликовать повторно.
- Confirm не пришёл (обрыв соединения, таймаут) — publisher не знает, принято ли сообщение, и обязан повторить.
  Отсюда дубликаты: надёжный publisher всегда даёт at-least-once, и consumer должен их переживать
  (см. [idempotent consumer](../../../../distributed-systems/distributed-transactions/idempotent-consumer/index.md)).
- AMQP-транзакции (`tx.select`) решают ту же задачу, но, по документации, снижают throughput в 250 раз.

**Persistent.** `delivery_mode=2` плюс durable-очередь. Без этого classic-очередь потеряет сообщения при рестарте узла;
quorum-очередь пишет на диск всегда.

**Mandatory.** Confirm положительный и для сообщения, которое exchange не смог никуда положить. Чтобы узнать об этом,
публикуют с `mandatory=true` и обрабатывают `basic.return` (он приходит раньше `basic.ack`) либо вешают на exchange
[alternate exchange](../exchanges-and-routing/index.md) — тогда возврата не будет, сообщение уйдёт в «ловушку».

Публикация пачки с подтверждениями и возвратами на php-amqplib:

```php
<?php

declare(strict_types=1);

use PhpAmqpLib\Connection\AMQPStreamConnection;
use PhpAmqpLib\Message\AMQPMessage;

require __DIR__ . '/vendor/autoload.php';

$connection = new AMQPStreamConnection('localhost', 5672, 'guest', 'guest', 'shop');
$channel = $connection->channel();
$channel->confirm_select();

$failed = [];
$channel->set_nack_handler(static function (AMQPMessage $message) use (&$failed): void {
    $failed[] = $message->get('message_id');
});
$channel->set_return_listener(
    static function (
        int $code,
        string $text,
        string $exchange,
        string $key,
        AMQPMessage $message,
    ) use (&$failed): void {
        $failed[] = $message->get('message_id');
    },
);

foreach ([['id' => 1001, 'key' => 'order.retail.paid'], ['id' => 1002, 'key' => 'nobody.listens']] as $event) {
    $message = new AMQPMessage(json_encode(['id' => $event['id']], JSON_THROW_ON_ERROR), [
        'message_id' => 'order-paid-' . $event['id'],
        'content_type' => 'application/json',
        'delivery_mode' => AMQPMessage::DELIVERY_MODE_PERSISTENT,
    ]);
    $channel->basic_publish($message, 'amq.topic', $event['key'], true);
}

$channel->wait_for_pending_acks_returns(5.0);
$channel->close();
$connection->close();
```

После `wait_for_pending_acks_returns` в `$failed` лежат идентификаторы сообщений, которые брокер отверг или вернул
как немаршрутизируемые (здесь — оба, пока к `amq.topic` не привязана ни одна очередь); исключение по таймауту
означает «статус неизвестен, публиковать заново». Чтобы публикация события не расходилась с записью в БД, пачку берут
из [outbox](../../../../distributed-systems/distributed-transactions/outbox/index.md).

## Сторона consumer'а

| Метод | Что делает | `requeue=true` | `requeue=false` |
|---|---|---|---|
| `basic.ack` | обработано, удалить | — | — |
| `basic.reject` | отказ от одного сообщения | вернуть в очередь | в DLX или удалить |
| `basic.nack` | то же, но умеет `multiple` (расширение RabbitMQ) | вернуть в очередь | в DLX или удалить |

- **Automatic ack** (`no_ack=true`) — сообщение считается доставленным в момент отправки в сокет. Упал consumer —
  всё, что было в его буфере, потеряно. Документация прямо называет режим небезопасным.
- **Manual ack** — подтверждать после того, как эффект обработки зафиксирован (транзакция в БД закоммичена).
  Подтверждение до обработки — это тот же at-most-once, только с лишним кодом.
- Неподтверждённые сообщения возвращаются в очередь при закрытии канала или соединения и приходят снова с флагом
  `redelivered=true` — возможно, другому consumer'у.
- Ack отправляется в том же канале, где получена доставка. Повторный ack или ack с чужим тегом закрывает канал:
  `PRECONDITION_FAILED - unknown delivery tag`.
- `multiple=true` подтверждает все теги до указанного включительно — экономит трафик, но одна ошибка в логике
  подтвердит необработанное.

**Таймаут подтверждения.** Если consumer держит сообщение без ack дольше `consumer_timeout` (по умолчанию 30 минут,
1 800 000 мс), брокер возвращает сообщение в очередь и отменяет consumer'а, а клиенту без поддержки consumer cancel
notifications закрывает канал с `PRECONDITION_FAILED`. С 4.3 таймаут действует только для quorum-очередей.
Переопределяется policy-ключом `consumer-timeout` или аргументом `x-consumer-timeout`. Долгая задача (отчёт, импорт
файла) либо укладывается в таймаут, либо подтверждается сразу и ведёт своё состояние в БД — увеличивать таймаут до
часов значит столько же ждать обнаружения зависшего воркера.

## Prefetch

`basic.qos` ограничивает число неподтверждённых сообщений, которые брокер держит выданными. В RabbitMQ значение с
`global=false` применяется **к каждому consumer'у** канала отдельно (в спецификации AMQP — ко всему каналу).
`global=true` — общий лимит на канал; с 4.3 он deprecated и выключен, quorum-очереди и streams отвечают на него
ошибкой канала.

- Без `basic.qos` лимита нет (`0` = бесконечность): брокер вытолкнет consumer'у всю очередь. Симптомы — память
  воркера растёт, один воркер забрал всё, остальные простаивают, при его падении разом переотправляются тысячи
  сообщений.
- `prefetch=1` — самое честное распределение и минимум потерь работы при падении, но на каждое сообщение нужен
  round-trip ack → заметно ниже throughput.
- Документация называет диапазон 100–300 оптимальным по throughput для типичного consumer'а; quorum-очереди
  ограничивают prefetch сверху значением 2000.
- Практическое правило: prefetch ≈ сколько сообщений воркер обработает за время, которое вы готовы потерять при его
  падении. Быстрые обработчики (миллисекунды) — десятки и сотни; медленные (секунды и больше) — 1–5.
- Узел может задать значение для consumer'ов, не вызвавших `basic.qos`:
  `{default_consumer_prefetch, {false, 250}}` в advanced config.

Метрика для подбора — consumer capacity (раньше consumer utilisation): доля времени, когда очередь могла сразу
отдать сообщение consumer'ам. Ниже 100 % при растущей очереди — нужно больше consumer'ов, быстрее обработка или выше
prefetch (см. [эксплуатацию](../operations/index.md)).

## Порядок сообщений

Очередь — FIFO, но порядок **обработки** сохраняется только при одном consumer'е и без повторных доставок:

- несколько consumer'ов на очереди обрабатывают параллельно — порядок между ними не определён;
- requeue возвращает сообщение на исходную позицию «если возможно», иначе ближе к голове очереди; пока оно
  возвращалось, следующие уже могли быть обработаны;
- повтор через DLX и очередь задержки заведомо ставит сообщение позади более новых.

Если порядок важен: один активный consumer на очередь (`x-single-active-consumer=true` — остальные ждут в резерве),
шардирование по ключу сущности на несколько очередей, а в самом сообщении — версия или порядковый номер сущности,
чтобы обработчик мог отбросить устаревшее. Последнее надёжнее всего: оно работает и при повторах.

## Dead letter exchange

Сообщение переопубликуется в DLX очереди, когда:

1. consumer отказался от него (`basic.reject`/`basic.nack` с `requeue=false`);
2. истёк TTL сообщения;
3. очередь превысила лимит длины и сообщение вытеснено;
4. в quorum-очереди превышен delivery limit.

Настраивать лучше policy — её можно менять без передеплоя приложений:

```bash
rabbitmqctl set_policy -p shop billing "^orders\.billing$" \
  '{"dead-letter-exchange":"orders.dlx","dead-letter-routing-key":"orders.billing","delivery-limit":5}' \
  --apply-to quorum_queues
```

Если DLX не существует в момент dead-lettering, сообщение молча удаляется. Без `dead-letter-routing-key` сохраняется
исходный routing key. К сообщению добавляются заголовки с историей; так выглядит сообщение, которое трижды прошло
цикл «отказ → очередь задержки → возврат»:

```json
{
  "x-death": [
    {"count": 3, "exchange": "jobs.retry", "queue": "jobs.retry.2s", "reason": "expired", "routing-keys": ["jobs"]},
    {"count": 3, "exchange": "", "queue": "jobs", "reason": "rejected", "routing-keys": ["jobs"]}
  ],
  "x-first-death-queue": "jobs",
  "x-first-death-reason": "rejected",
  "x-last-death-queue": "jobs.retry.2s",
  "x-last-death-reason": "expired"
}
```

`reason` принимает значения `rejected`, `expired`, `maxlen`, `delivery_limit`; записи агрегируются по паре
«очередь + причина», поэтому число попыток читают из `count`.

Dead-lettering — это публикация, и она может не удаться. По умолчанию стратегия **at-most-once**: сообщение удаляется
из исходной очереди сразу, без подтверждения от целевой, — при недоступной целевой очереди оно теряется. Quorum-очереди
умеют **at-least-once**: нужны `dead-letter-strategy=at-least-once`, `overflow=reject-publish` и настроенный DLX;
рекомендуется задать `max-length`, потому что неподтверждённые dead-lettered сообщения остаются в исходной очереди
и считаются в её лимит. Что делать с содержимым DLQ дальше — в
[dead-letter queue](../../../async-processing/patterns/dead-letter-queue/index.md).

## Повторы с задержкой

Мгновенный requeue при недоступной зависимости превращает очередь в горячий цикл. Варианты задержки:

**TTL + DLX.** Основная очередь отправляет отказы в очередь ожидания, у той есть TTL и DLX обратно в основную:

```bash
rabbitmqadmin --vhost shop exchanges declare --name jobs.retry --type direct --durable true
rabbitmqadmin --vhost shop queues declare --name jobs --type quorum --durable true
rabbitmqadmin --vhost shop queues declare --name jobs.retry.30s --type quorum --durable true
rabbitmqadmin --vhost shop bindings declare --source jobs.retry --destination-type queue \
  --destination jobs.retry.30s --routing-key jobs
rabbitmqctl set_policy -p shop jobs "^jobs$" \
  '{"dead-letter-exchange":"jobs.retry","dead-letter-routing-key":"jobs"}' --apply-to queues
rabbitmqctl set_policy -p shop jobs-retry "^jobs\.retry\.30s$" \
  '{"message-ttl":30000,"dead-letter-exchange":"","dead-letter-routing-key":"jobs"}' --apply-to queues
```

Consumer при временной ошибке делает `reject` с `requeue=false`, через 30 секунд сообщение возвращается. Число попыток
он читает из `x-death[].count` и после N-й сам перекладывает сообщение в «парковочную» очередь — брокер этот цикл
не ограничивает. Тонкости:

- TTL задавать на очередь, а не на сообщение (`expiration`): истёкшие сообщения удаляются только с головы очереди,
  и сообщение с TTL 5 секунд простоит за сообщением с TTL 10 минут. Разные задержки — разные очереди
  (`retry.10s`, `retry.1m`, `retry.10m`).
- Пустой `dead-letter-exchange` — это default exchange: сообщение вернётся ровно в очередь `jobs`, а не всем
  подписчикам исходного exchange.
- TTL при requeue не сбрасывается.

**Delayed retry в quorum-очередях (с 4.3).** Задержка встроена в очередь: возвращённое сообщение становится доступным
через `min(delayed-retry-min × delivery_count, delayed-retry-max)` миллисекунд.

```bash
rabbitmqctl set_policy -p shop billing "^orders\.billing$" \
  '{"delayed-retry-type":"failed","delayed-retry-min":1000,"delayed-retry-max":30000,
    "delivery-limit":10,"dead-letter-exchange":"orders.dlx"}' \
  --priority 10 --apply-to quorum_queues
```

`delayed-retry-type`: `disabled` (по умолчанию), `failed` — задерживать только возвраты, увеличившие счётчик
доставок, `returned` — только не увеличившие, `all` — любые. Документация рекомендует этот механизм вместо цикла
TTL + DLX: дополнительных очередей не нужно, а лимит попыток обеспечивает delivery limit. Задержка линейная, не
экспоненциальная.

**Отложенные сообщения (с 4.4).** Publisher ставит заголовок `x-opt-delivery-time` (Unix-время в миллисекундах, тип
`long`) — quorum-очередь примет и реплицирует сообщение сразу, а consumer'ам отдаст в указанный момент. Плагин не
нужен; отложенные сообщения считаются в лимит длины очереди.

Общие принципы backoff и бюджета повторов — в
[retry-mechanisms](../../../async-processing/patterns/retry-mechanisms/index.md).

### Где повторять: в процессе, в приложении или в брокере

| | Повтор внутри обработчика | Повтор через очередь по решению приложения | Повтор силами брокера |
|---|---|---|---|
| Механизм | цикл `try` + `sleep` вокруг вызова | `reject` в очередь задержки, `release($delay)` в Laravel | requeue, delayed retry, delivery limit |
| Где ждёт сообщение | в памяти consumer'а, остаётся unacked | в очереди брокера | в очереди брокера |
| Занимает слот prefetch на время паузы | да | нет | нет |
| Переживает падение consumer'а | нет: счётчик попыток теряется | да | да |
| Кто считает попытки | локальная переменная | приложение: `x-death[].count`, `attempts` | брокер: `x-delivery-count` |
| Порядок сообщений | сохраняется | нарушается | нарушается |
| Различает временную и постоянную ошибку | да | да | нет: брокер не видит причину |
| Для чего | секундный сбой сети, 1–2 попытки | недоступная зависимость, минуты и часы | падение процесса, страховка от poison message |

Уровни складываются, а не заменяют друг друга: 3 попытки HTTP-клиента внутри обработчика × 5 доставок из очереди — это
до 15 обращений к зависимости на одно сообщение. Рабочее сочетание: внутри обработчика — не больше одной-двух быстрых
попыток с общим дедлайном меньше таймаута подтверждения; длинные паузы — только через очередь; delivery limit брокера —
последний рубеж, а не основной счётчик. Повторяет один слой — тот, что ближе всего к отказавшей зависимости.

### Бюджет повторов

Лимит попыток на сообщение не защищает систему в целом: когда зависимость лежит, повторяется каждое сообщение, и
нагрузка на неё растёт во столько раз, сколько попыток разрешено. Бюджет ограничивает долю повторов в потоке:

```text
повторы за окно ≤ k × первичные обработки за окно
```

Google SRE описывает оба лимита вместе: до трёх попыток на запрос и не более 10 % повторов от числа запросов клиента.
С одним лимитом на запрос поток к перегруженному backend'у вырастает почти до 3×, с бюджетом — до 1,1×.

Пример для consumer'а: воркеры обрабатывают 200 сообщений в секунду, `k = 0,1`, окно — 10 секунд. За окно допустимо
200 повторов. Зависимость отказала, и ошибкой заканчиваются 60 % обработок — 1200 за окно. Первые 200 идут в короткую
очередь задержки (`retry.10s`), остальные 1000 — сразу в длинную (`retry.10m`) или в парковочную очередь: их быстрый
повтор только продлит отказ. Реализация — token bucket в общем хранилище воркеров (Redis): успешная обработка
добавляет `k` токена, быстрый повтор тратит один, при пустом ведре повтор откладывается надолго.

Доля повторов — ещё и метрика. Счётчики ведёт приложение (имена здесь условные), алерт — на превышение бюджета:

```promql
sum(rate(queue_job_retries_total[5m])) / sum(rate(queue_job_processed_total[5m])) > 0.1
```

Бюджет дополняет circuit breaker: бюджет сглаживает частичный отказ, breaker останавливает обращения при полном.

## Poison messages

Сообщение, на котором обработчик падает всегда (битый формат, ошибка в коде), при `requeue=true` вернётся в голову
очереди и заблокирует её. В classic-очереди защиты нет. В quorum-очереди работает delivery limit (20 по умолчанию с
4.0): сверх лимита сообщение уходит в DLX с причиной `delivery_limit` или удаляется, если DLX нет — поэтому DLX на
quorum-очереди нужен всегда.

С 4.3 лимит считается по `delivery-count`, и не каждый возврат его увеличивает:

| Событие | Увеличивает счётчик |
|---|---|
| `basic.reject` с requeue | да |
| падение consumer'а, обрыв соединения, закрытие канала | да |
| `basic.nack` с requeue | **нет** |
| таймаут подтверждения | нет |

Consumer, который рассчитывает на лимит брокера, должен возвращать сообщения через `basic.reject`: на `basic.nack`
poison message будет ходить по кругу бесконечно. Текущее значение счётчика приходит в заголовке `x-delivery-count`.

## Redrive: возврат сообщений из DLQ

Redrive — возврат сообщений из dead-очереди в работу после устранения причины. Встроенной кнопки у RabbitMQ нет,
штатный инструмент — динамический shovel. Порядок:

1. **Найти и устранить причину.** `x-first-death-reason` и `x-death` показывают, как сообщение попало в DLQ. В
   quorum-очереди сообщение читается без изъятия: `rabbitmq-queues peek --vhost shop orders.billing.dlq 1`. Пока
   исправление не выкачено, redrive только прогонит сообщения по тому же кругу.
2. **Проверить, что повтор безопасен.** Сообщения могли устареть (заказ отменён, цена изменилась), а часть —
   исполниться до ошибки; обработчик обязан быть идемпотентным.
3. **Перелить пробную порцию.** Плагин `rabbitmq_shovel` должен быть включён (`rabbitmq_shovel_management` — для UI).

   ```bash
   rabbitmqctl set_parameter -p shop shovel redrive-orders-billing \
     '{"src-protocol":"amqp091","src-uri":"amqp:///shop","src-queue":"orders.billing.dlq",
       "dest-protocol":"amqp091","dest-uri":"amqp:///shop","dest-queue":"orders.billing",
       "src-delete-after":100,"ack-mode":"on-confirm","src-prefetch-count":50}'
   rabbitmqctl shovel_status --formatter=pretty_table
   ```

4. **Посмотреть на результат**: длина DLQ, ошибки consumer'ов, не вернулись ли сообщения обратно. Затем перелить
   остальное тем же параметром с `"src-delete-after":"queue-length"`.
5. **Убрать shovel**, если он не удалился сам: `rabbitmqctl clear_parameter -p shop shovel redrive-orders-billing`.

Детали:

- `src-delete-after` задаёт, когда shovel удалит себя: число — после стольких сообщений, `queue-length` — после
  переноса того, что было в очереди на момент старта, `never` (по умолчанию) — никогда. С `never` shovel
  превращает DLQ в транзитную очередь: всё, что упадёт туда позже, сразу уедет обратно.
- `ack-mode=on-confirm` (по умолчанию) снимает сообщение с DLQ только после подтверждения целевой очередью.
- Ограничителя скорости у shovel нет: `src-prefetch-count` (по умолчанию 1000) — это число неподтверждённых сообщений
  в полёте. Целевая очередь наполняется быстро, а нагрузку на зависимости определяют prefetch и число consumer'ов.
  Если нужно дозировать — переливают порциями через числовой `src-delete-after`.
- `dest-queue` публикует через default exchange прямо в очередь. Публикация в исходный exchange раздала бы
  сообщения всем его подписчикам, а не только той очереди, где случился сбой.
- Shovel переопубликовывает сообщение с его заголовками, `x-death` сохраняется. Consumer, который считает попытки
  по `x-death[].count`, даст вернувшемуся сообщению одну попытку и снова отправит его в парковку. Если нужен полный
  цикл повторов — возвращать скриптом, который публикует тело без `x-death`, либо учитывать в лимите только записи
  позже отметки redrive. С RabbitMQ 4.0 брокер не интерпретирует `x-death`, пришедший от клиента: для
  переопубликованного сообщения он ведёт историю заново и старые `count` не увеличивает, поэтому поведение счётчика
  после redrive нужно проверить на своей версии. Счётчик `x-delivery-count` относится к очереди и для переопубликованного сообщения
  начинается заново.
- URI `amqp:///shop` без хоста — соединение с локальным узлом, vhost `shop`.

**Amazon SQS** для сравнения: механизм встроен в сервис. На исходной очереди задают redrive policy —
`deadLetterTargetArn` и `maxReceiveCount` (после стольких получений без удаления сообщение уходит в DLQ). На самой
DLQ — redrive allow policy: `allowAll` (по умолчанию), `denyAll` или `byQueue` со списком до 10 исходных очередей.
DLQ должна быть в том же аккаунте и регионе. Обратный перенос — `StartMessageMoveTask`: `SourceArn` — DLQ,
`DestinationArn` — куда (если пусто, сообщения возвращаются в исходные очереди), `MaxNumberOfMessagesPerSecond` — до
500; на очередь допускается одна активная задача, её отменяет `CancelMessageMoveTask`. В standard-очереди срок
хранения считается от исходной постановки в очередь, поэтому retention у DLQ делают больше, чем у исходной.

## Пример consumer'а

Очередь `orders.billing` из [примера топологии](../exchanges-and-routing/index.md): quorum, `x-delivery-limit=5`,
DLX `orders.dlx`.

```php
<?php

declare(strict_types=1);

use PhpAmqpLib\Connection\AMQPStreamConnection;
use PhpAmqpLib\Message\AMQPMessage;

require __DIR__ . '/vendor/autoload.php';

final class PermanentFailure extends RuntimeException
{
}

function handle(array $order): void
{
    if (!isset($order['id'])) {
        throw new PermanentFailure('order id is missing');
    }
}

$connection = new AMQPStreamConnection('localhost', 5672, 'guest', 'guest', 'shop');
$channel = $connection->channel();
$channel->basic_qos(0, 20, false);

$channel->basic_consume(
    queue: 'orders.billing',
    no_ack: false,
    callback: static function (AMQPMessage $message): void {
        try {
            handle(json_decode($message->getBody(), true, 512, JSON_THROW_ON_ERROR));
            $message->ack();
        } catch (JsonException | PermanentFailure) {
            $message->reject(false);
        } catch (Throwable) {
            $message->reject(true);
        }
    },
);

$channel->consume();
$channel->close();
$connection->close();
```

Три исхода: успех — `ack`; ошибка, которую повтор не исправит (невалидный JSON, нарушенный контракт), — `reject` без
requeue, сообщение сразу в DLX с причиной `rejected`; всё остальное считается временным — `reject` с requeue, и после
пяти неудач брокер сам отправит сообщение в DLX с причиной `delivery_limit`. `handle` должен быть идемпотентным:
повторная доставка возможна и после успешной обработки, если ack не дошёл до брокера.

## Чек-лист

- Publisher: confirms включены, сообщения persistent, есть обработка nack/return и повтор при неизвестном статусе.
- Очередь: quorum, DLX и delivery limit заданы policy, на DLQ есть алерт.
- Consumer: manual ack после фиксации эффекта, prefetch задан явно, временные и постоянные ошибки различаются,
  обработчик идемпотентен.
- Немаршрутизируемые сообщения: `mandatory` или alternate exchange.

## Источники

- [Consumer Acknowledgements and Publisher Confirms — RabbitMQ 4.4](https://www.rabbitmq.com/docs/confirms)
- [Publishers](https://www.rabbitmq.com/docs/publishers)
- [Consumers](https://www.rabbitmq.com/docs/consumers)
- [Consumer Prefetch](https://www.rabbitmq.com/docs/consumer-prefetch)
- [Dead Letter Exchanges](https://www.rabbitmq.com/docs/dlx)
- [Configuring Dynamic Shovels](https://www.rabbitmq.com/docs/shovel-dynamic) и
  [rabbitmq-queues(8)](https://www.rabbitmq.com/docs/man/rabbitmq-queues.8)
- [Amazon SQS: Using dead-letter queues](https://docs.aws.amazon.com/AWSSimpleQueueService/latest/SQSDeveloperGuide/sqs-dead-letter-queues.html)
  и [StartMessageMoveTask](https://docs.aws.amazon.com/AWSSimpleQueueService/latest/APIReference/API_StartMessageMoveTask.html)
- [Google SRE Book: Handling Overload](https://sre.google/sre-book/handling-overload/) — бюджет повторов
- [Time-To-Live and Expiration](https://www.rabbitmq.com/docs/ttl)
- [Quorum Queues](https://www.rabbitmq.com/docs/quorum-queues)
- [Queue Length Limit](https://www.rabbitmq.com/docs/maxlength)
