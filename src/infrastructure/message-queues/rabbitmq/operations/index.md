# Эксплуатация RabbitMQ: мониторинг, policies, аварии

RabbitMQ редко ломается внезапно: почти каждой аварии предшествует растущая очередь, растущее число неподтверждённых
сообщений или приближение к порогу памяти и диска. Страница — о том, какие сигналы собирать, как менять поведение
очередей без передеплоя приложений и что смотреть, когда уже горит. Дефолты сверены с документацией RabbitMQ 4.4;
команды и имена метрик проверены на узле 3.13.7.

## Что мониторить

| Сигнал | Что означает | Когда тревожиться |
|---|---|---|
| `messages_ready` по очереди | backlog: consumer'ы не успевают | растёт дольше обычного пика нагрузки |
| `messages_unacknowledged` | выдано, но не подтверждено | упёрлось в `prefetch × consumers` и не падает — consumer'ы зависли |
| consumers по очереди | есть ли кому читать | 0 на рабочей очереди |
| consumer capacity | доля времени, когда очередь могла сразу отдать сообщение | заметно ниже 100 % при растущем backlog |
| длина DLQ и «ловушки» AE | отказы обработки и ошибки маршрутизации | любое значение больше нуля |
| redelivered rate | повторные доставки | всплеск — падают consumer'ы или идёт цикл requeue |
| память узла к лимиту | близость memory alarm | выше 80 % лимита |
| свободный диск к лимиту | близость disk alarm | запас меньше объёма RAM узла |
| file descriptors, соединения, каналы | утечки соединений и каналов | монотонный рост |
| connection churn | клиенты открывают соединение на каждое сообщение | сотни открытий в секунду |

Consumer capacity равна 0 % у очереди без consumer'ов и 100 % у очереди с consumer'ами, но без потока сообщений —
смотреть на неё имеет смысл только вместе с длиной очереди.

Management UI хранит данные за последние часы и сам создаёт нагрузку; для долгосрочного мониторинга документация
рекомендует Prometheus и Grafana.

## Prometheus-плагин

Плагин `rabbitmq_prometheus` (`rabbitmq-plugins enable rabbitmq_prometheus`) слушает порт 15692.

| Endpoint | Что отдаёт |
|---|---|
| `/metrics` | агрегаты по узлу: размер ответа не зависит от числа очередей, но и алерт на конкретную очередь невозможен |
| `/metrics/per-object` | все метрики по каждой очереди, соединению, каналу — на больших инсталляциях тяжёлый |
| `/metrics/detailed?family=...&vhost=...` | только запрошенные семейства, префикс `rabbitmq_detailed_` |

Практичная схема — два scrape job: агрегаты для здоровья узла и `detailed` с парой семейств для очередей.

```yaml
scrape_configs:
  - job_name: rabbitmq
    scrape_interval: 30s
    static_configs:
      - targets: ['rabbit-1:15692', 'rabbit-2:15692', 'rabbit-3:15692']
  - job_name: rabbitmq-queues
    scrape_interval: 30s
    metrics_path: /metrics/detailed
    params:
      family: [queue_coarse_metrics, queue_consumer_count]
      vhost: [shop]
    static_configs:
      - targets: ['rabbit-1:15692', 'rabbit-2:15692', 'rabbit-3:15692']
```

Семейство `queue_coarse_metrics` даёт `rabbitmq_detailed_queue_messages_ready`, `..._messages_unacked`,
`..._messages`; `queue_consumer_count` — `rabbitmq_detailed_queue_consumers`. Рекомендуемый интервал сбора в
production — 15–30 секунд; чаще опрашивать бессмысленно, потому что сам узел обновляет статистику раз в
`collect_statistics_interval` (5000 мс по умолчанию). Для `rate()` брать окно не меньше четырёх интервалов сбора.

Запросы PromQL:

```promql
max by (vhost, queue) (rabbitmq_detailed_queue_messages_ready) > 10000

max by (vhost, queue) (rabbitmq_detailed_queue_messages_ready) > 0
  and max by (vhost, queue) (rabbitmq_detailed_queue_consumers) == 0

deriv(rabbitmq_detailed_queue_messages_ready{queue="orders.billing"}[15m]) > 0

max by (vhost, queue) (rabbitmq_detailed_queue_messages_ready{queue=~".*\\.dead"}) > 0

rabbitmq_process_resident_memory_bytes / rabbitmq_resident_memory_limit_bytes > 0.8

rabbitmq_disk_space_available_bytes < 2 * rabbitmq_disk_space_available_limit_bytes

rabbitmq_alarms_memory_used_watermark + rabbitmq_alarms_free_disk_space_watermark > 0

sum(rate(rabbitmq_global_messages_unroutable_dropped_total[5m])) > 0

sum by (queue_type) (rate(rabbitmq_global_messages_dead_lettered_delivery_limit_total[5m])) > 0

sum(rate(rabbitmq_global_messages_redelivered_total[5m]))
  / sum(rate(rabbitmq_global_messages_delivered_total[5m])) > 0.1

rabbitmq_process_open_fds / rabbitmq_process_max_fds > 0.8
```

По порядку: backlog выше порога; в очереди есть сообщения, а consumer'ов нет; очередь растёт 15 минут подряд; в DLQ
что-то появилось; память и диск близки к порогам; alarm уже сработал; сообщения отбрасываются как немаршрутизируемые;
срабатывает delivery limit; больше 10 % доставок — повторные; заканчиваются file descriptors. `max by` нужен потому,
что метрику одной очереди отдаёт каждый узел кластера. Пороги 10000 и 0.1 — заготовки, их подбирают под нагрузку.
Про сами алерты — в [alerting](../../../observability/alerting/index.md), про экспортеры и PromQL —
в [Prometheus](../../../observability/metrics/prometheus/index.md).

## Alarms: память и диск

**Memory alarm.** Порог `vm_memory_high_watermark.relative`, по умолчанию 0.6 — около 60 % обнаруженной RAM
(RabbitMQ 4.4). Это точка включения throttling, а не жёсткий предел: узел может занять больше. В контейнерах
относительный порог не рекомендуется — узел может неверно определить лимит cgroup; задают абсолютный:

```ini
vm_memory_high_watermark.absolute = 4Gi
disk_free_limit.absolute = 4GB
```

**Disk alarm.** Порог `disk_free_limit`, по умолчанию 50 МБ на разделе с данными — значение для ноутбука, не для
production. Документация советует ставить порог примерно равным объёму RAM узла. Свободное место проверяется минимум
раз в 10 секунд, чаще при приближении к порогу.

Что происходит при alarm на **любом** узле:

- все соединения, которые публикуют, блокируются на **всех** узлах кластера: брокер перестаёт читать из сокета;
- consumer'ы продолжают получать сообщения — это и есть способ выйти из alarm;
- соединение в `list_connections` показывает `blocking` (ещё не публиковало) или `blocked` (публиковало и
  остановлено); клиент может получать уведомления `connection.blocked`;
- для приложения публикация просто зависает и в итоге падает по таймауту. HTTP-запрос, который синхронно публикует
  событие, повиснет вместе с ней — у публикации должен быть таймаут, а publisher и consumer должны жить в разных
  соединениях, чтобы блокировка не остановила подтверждения.

**Flow control** — отдельный, штатный механизм: соединение в состоянии `flow` публикует быстрее, чем очереди успевают
принимать, и брокер несколько раз в секунду приостанавливает чтение из него. Для клиента это выглядит как узкий
канал. Постоянный `flow` — признак того, что узкое место в диске, репликации или consumer'ах, а не ошибка.

## Policies

Policy накладывает аргументы на очереди и exchanges по регулярному выражению имени — без передеплоя приложений
и без пересоздания очередей. Через policy стоит задавать всё, что может поменяться: TTL, лимиты длины, DLX,
delivery limit, delayed retry. Нельзя задать policy то, что фиксируется при объявлении: тип очереди,
`x-single-active-consumer`, число приоритетов classic-очереди.

```bash
rabbitmqctl set_policy -p shop billing "^orders\.billing$" \
  '{"dead-letter-exchange":"orders.dlx","delivery-limit":5,"max-length":500000,"overflow":"reject-publish"}' \
  --priority 10 --apply-to quorum_queues
rabbitmqctl set_operator_policy -p shop limits ".*" '{"max-length":1000000}' --apply-to queues
rabbitmqctl list_policies -p shop
rabbitmqctl list_queues -p shop name policy operator_policy effective_policy_definition
rabbitmqctl clear_policy -p shop billing
```

Правила, о которые спотыкаются:

- К объекту применяется **одна** policy — с наибольшим `priority` среди подошедших. Две policy «одна про DLX, другая
  про TTL» на одну очередь не складываются: вторая просто не действует. Всё нужное — в одном definition. При равных
  приоритетах выбор недетерминирован.
- `--apply-to`: `queues`, `classic_queues`, `quorum_queues`, `streams`, `exchanges`, `all`.
- Аргумент, заданный клиентом при объявлении (`x-…`), как правило, сильнее policy; для числовых значений действует
  меньшее.
- **Operator policy** — страховка администратора поверх обычных: разрешён ограниченный набор ключей (`max-length`,
  `max-length-bytes`, `message-ttl`, `expires`, `delivery-limit`, `overflow`, `target-group-size` и др.), при
  конфликте с обычной policy побеждает более консервативное значение.
- Лимит длины с `overflow=drop-head` (по умолчанию) молча выбрасывает самые старые сообщения (или отправляет их
  в DLX); `reject-publish` вместо этого отвечает publisher'у `basic.nack` — при включённых confirms.

В `rabbitmqadmin` v2 есть `policies list_matching_object --name <очередь> --type queues` — показывает, какие policy
подходят объекту, — и `policies list_conflicting` для поиска policy с равным приоритетом.

## Диагностика

```bash
rabbitmq-diagnostics -q check_running
rabbitmq-diagnostics -q check_local_alarms
rabbitmq-diagnostics -q alarms
rabbitmq-diagnostics -q check_port_connectivity
rabbitmq-diagnostics -q check_if_node_is_quorum_critical
rabbitmq-diagnostics memory_breakdown --unit MB
rabbitmqctl list_queues -p shop name type messages_ready messages_unacknowledged consumers state
rabbitmqctl list_connections name user state channels
rabbitmqctl list_channels connection number consumer_count messages_unacknowledged prefetch_count confirm
rabbitmqctl list_consumers -p shop
rabbitmq-queues quorum_status -p shop orders.billing
```

Проверки `check_*` возвращают ненулевой код при проблеме (`check_local_alarms` при memory alarm — 69) и годятся для
readiness-проб и скриптов. `check_if_node_is_quorum_critical` отвечает, можно ли сейчас остановить узел, не оставив
какую-нибудь quorum-очередь без большинства, — его запускают перед рестартом при обновлении.

## Аварийные сценарии

**Очередь растёт.** `list_queues`: если `consumers = 0` — потребитель не запущен или не может подключиться; если
consumer'ы есть, а `messages_unacknowledged` стоит на `prefetch × consumers` — они заняты или зависли (дальше
`list_channels` покажет, у кого сколько неподтверждённых); если unacked мало, а ready растёт — обработка быстрая, но
её не хватает: добавлять consumer'ов или поднимать prefetch. Пока разбираетесь, смотрите на запас по памяти и диску:
backlog в quorum-очереди занимает диск.

**Publisher'ы зависли, ошибок нет.** `rabbitmq-diagnostics alarms`, затем `list_connections` — состояние `blocked`.
Причина — память или диск на одном из узлов. Лечение — дать consumer'ам разобрать очереди или освободить диск;
`rabbitmqctl set_vm_memory_high_watermark 0.7` и `set_disk_free_limit` сдвигают порог до рестарта узла, но это
отсрочка. `memory_breakdown` покажет, что занимает память: очереди, соединения или бинарные данные.

**Сообщение обрабатывается бесконечно.** Высокий redelivered rate при неизменной длине очереди, один и тот же
payload в логах consumer'а. Это poison message и `requeue=true`. В quorum-очереди проверьте, что consumer использует
`basic.reject`, а не `basic.nack` (с 4.3 nack не увеличивает счётчик доставок), и что delivery limit не выключен.
Подробности — в [надёжной доставке](../reliability/index.md).

**Сообщения пропадают.** По очереди: растёт ли `rabbitmq_global_messages_unroutable_dropped_total` (нет binding,
опечатка в ключе); есть ли на очереди `message-ttl` или `max-length` без DLX (`effective_policy_definition`);
не включён ли auto-ack у consumer'а (`list_consumers`, колонка ack required); публикует ли приложение с confirms.

**Consumer'ы отваливаются с `PRECONDITION_FAILED`.** Варианты: таймаут подтверждения (30 минут по умолчанию,
в логе узла — предупреждение о consumer timeout); повторный ack или ack в чужом канале (`unknown delivery tag`);
объявление очереди с аргументами, отличными от существующих.

**Quorum-очередь недоступна.** `quorum_status` показывает, сколько членов онлайн. Без большинства очередь стоит
и на запись, и на чтение, пока узлы не вернутся. Если узлы потеряны безвозвратно, очередь удаляют принудительно
и создают заново — сообщения при этом теряются, поэтому узлы quorum-очередей разносят по зонам доступности
и не обновляют одновременно.

**Диск закончился раньше, чем сработал alarm.** Типично при пороге 50 МБ по умолчанию: под нагрузкой узел успевает
записать больше за время между проверками. Порог диска — первая настройка, которую меняют после установки.

## Источники

- [Monitoring — RabbitMQ 4.4](https://www.rabbitmq.com/docs/monitoring)
- [Monitoring with Prometheus and Grafana](https://www.rabbitmq.com/docs/prometheus)
- [rabbitmq_prometheus: список метрик](https://github.com/rabbitmq/rabbitmq-server/blob/main/deps/rabbitmq_prometheus/metrics.md)
- [Memory and Disk Alarms](https://www.rabbitmq.com/docs/alarms)
- [Memory Threshold and Limit](https://www.rabbitmq.com/docs/memory)
- [Free Disk Space Alarms](https://www.rabbitmq.com/docs/disk-alarms)
- [Flow Control](https://www.rabbitmq.com/docs/flow-control)
- [Policies](https://www.rabbitmq.com/docs/policies)
