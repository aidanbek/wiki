# Prometheus

Система сбора и хранения метрик: сама ходит к приложениям по HTTP, складывает samples в локальную TSDB и отвечает на
запросы [PromQL](../promql/index.md). Страница сверена с документацией Prometheus 3.17 (декабрь 2026; LTS-ветка — 3.13).

## Модель данных

- Sample — пара «timestamp, float64» (или native histogram).
- Time series — поток samples с одним набором labels. Имя метрики — тоже label, `__name__`.
- Запись `http_requests_total{method="GET",status="200"}` и запись с `status="500"` — две разные series.

Число series у метрики равно произведению числа значений всех её labels. Это главный факт о стоимости Prometheus:
память, диск и время запросов растут от числа активных series, а не от числа запросов к приложению.

Соглашения об именах из документации: базовые единицы (`_seconds`, `_bytes`, не миллисекунды), у накопительных
счётчиков суффикс `_total`, доли — в диапазоне 0–1, имя label не дублируется в имени метрики.

## Типы метрик

| Тип | Что хранит | Когда брать | Чем читать |
|---|---|---|---|
| Counter | монотонно растущее число, сброс в 0 при рестарте | события: запросы, ошибки, байты | `rate()`, `increase()` |
| Gauge | текущее значение, растёт и падает | длина очереди, память, число воркеров | как есть, `avg_over_time()`, `delta()` |
| Histogram (classic) | счётчики по bucket'ам `_bucket{le=…}`, плюс `_sum` и `_count` | latency и размеры, когда нужны перцентили по нескольким инстансам | `histogram_quantile()` |
| Summary | готовые квантили `{quantile=…}`, плюс `_sum` и `_count` | квантиль одного процесса, агрегация не нужна | как есть |
| Native histogram | один составной sample с динамическими bucket'ами | то же, что histogram, с большей точностью и меньшим числом series | `histogram_quantile()`, `histogram_fraction()` |

Как выбирать:

- Считаешь события — counter. Gauge «число запросов за минуту» — ошибка: значение зависит от момента scrape, а
  рестарт процесса выглядит как провал.
- Нужен перцентиль latency сервиса из нескольких инстансов — histogram. Квантили summary посчитаны внутри одного
  процесса, и усреднять их между инстансами нельзя; bucket'ы гистограммы складываются. Подробнее —
  [percentiles](../../../../fundamentals/performance/percentiles/index.md).
- У classic histogram границы bucket'ов выбираются заранее, и точность перцентиля ограничена шириной bucket'а, в
  который он попал. Ставь границы около порогов, которые тебя интересуют (SLO в 500 мс — значит есть bucket `0.5`).
  Каждый bucket — отдельная series на каждую комбинацию остальных labels: 12 bucket'ов и 50 маршрутов дают
  12 × 50 + 2 × 50 = 700 series на инстанс.

### Native histograms

Статус по спецификации: экспериментальные с v2.40 (ноябрь 2022), стабильные начиная с v3.8. Сбор всё равно включается
явно — `scrape_native_histograms: true` в `global` или в конкретном `scrape_config` (по умолчанию `false`; спецификация
обещает `true` по умолчанию в v4). Флаг `--enable-feature=native-histograms` с v3.9 ничего не делает.

Ограничения, из-за которых их нельзя включить «просто так»:

- Передаются только в protobuf-формате экспозиции. Классический текстовый формат их не поддерживает, и расширять его
  не планируют.
- В клиентских библиотеках поддержка, по документации, есть в Go и Java. PHP-клиент отдаёт текстовый формат, поэтому
  для PHP-приложения остаются classic histograms.
- Промежуточный вариант — `convert_classic_histograms_to_nhcb: true`: Prometheus при scrape превращает classic
  histogram в native histogram с теми же границами (NHCB). Точность не растёт, но вместо десятка series на
  гистограмму хранится одна.

## Pull-модель и service discovery

Prometheus сам опрашивает targets по расписанию. Значения по умолчанию: `scrape_interval` 1m, `scrape_timeout` 10s,
`evaluation_interval` 1m. Следствия pull-модели:

- На каждый scrape Prometheus пишет метрику `up` (1 — получилось, 0 — нет). Мониторинг «жив ли инстанс» бесплатный.
- Приложению не нужно знать адрес мониторинга, а нагрузку от сбора задаёт сервер, а не клиенты.
- Короткоживущий процесс может не дожить до scrape. Для итогов batch-задач есть Pushgateway; документация называет
  это единственным оправданным применением. Для обычных сервисов он плох: единая точка отказа, пропадает `up`,
  отправленные series остаются навсегда, пока их не удалить вручную.

Список targets берётся из service discovery: `kubernetes_sd_configs` (роли `node`, `service`, `pod`, `endpoints`,
`endpointslice`, `ingress`), `consul_sd_configs`, `ec2_sd_configs`, `dns_sd_configs`, `file_sd_configs`,
`http_sd_configs`, `static_configs` и ещё около тридцати механизмов. Discovery отдаёт targets с метаданными в labels
`__meta_*`, а `relabel_configs` решают, кого опрашивать и какие labels оставить.

```yaml
global:
  scrape_interval: 30s
  scrape_timeout: 10s
  evaluation_interval: 30s

rule_files:
  - recording.rules.yml
  - alerts.rules.yml

alerting:
  alertmanagers:
    - static_configs:
        - targets: ["alertmanager-0:9093", "alertmanager-1:9093"]

scrape_configs:
  - job_name: kubernetes-pods
    sample_limit: 5000
    label_limit: 30
    kubernetes_sd_configs:
      - role: pod
    relabel_configs:
      - source_labels: [__meta_kubernetes_pod_annotation_prometheus_io_scrape]
        action: keep
        regex: "true"
      - source_labels: [__meta_kubernetes_namespace]
        target_label: namespace
      - source_labels: [__meta_kubernetes_pod_name]
        target_label: pod
      - source_labels: [__meta_kubernetes_pod_label_app_kubernetes_io_name]
        target_label: job
    metric_relabel_configs:
      - source_labels: [__name__]
        regex: "go_gc_duration_seconds.*"
        action: drop
      - regex: "request_id|user_id"
        action: labeldrop
```

Здесь опрашиваются только pod'ы с аннотацией `prometheus.io/scrape: "true"`; `job` берётся из label
`app.kubernetes.io/name`. `relabel_configs` работают до scrape над targets, `metric_relabel_configs` — после scrape над
каждым sample: это последний рубеж, где можно выбросить лишнюю метрику или label. Оба Alertmanager перечислены явно:
между ними нельзя ставить балансировщик (см. [Alertmanager](../../alerting/alertmanager/index.md)).

Проверка перед выкаткой: `promtool check config prometheus.yml`.

## Кардинальность

Рекомендации из документации по инструментированию: у большинства метрик labels нет вообще, кардинальность одной
метрики стоит держать ниже 10, а метрика с кардинальностью больше 100 — повод искать другое решение.

Что нельзя класть в labels: идентификаторы пользователя, заказа, запроса, trace id, e-mail, IP клиента, полный URL
с параметрами, текст ошибки. Вместо URL — шаблон маршрута (`/api/orders/{id}`), вместо текста ошибки — её класс из
короткого закрытого списка. Отдельное значение для «всего остального» (`route="other"`) лучше, чем неизвестный путь
от сканера в label.

Как найти, что раздуло базу:

```promql
topk(10, count by (__name__, job) ({__name__=~".+"}))
```

```promql
count by (route) (http_requests_total)
```

```promql
sum by (job) (scrape_samples_post_metric_relabeling)
```

Первый запрос — десять самых «толстых» метрик (он тяжёлый, не ставь его на дашборд). Второй — сколько series даёт
каждое значение подозрительного label. Третий — сколько samples приносит каждый job за один scrape. Общая картина
есть в UI: Status → TSDB Status.

Защита на стороне сервера — лимиты в `scrape_config`: `sample_limit`, `label_limit`, `label_name_length_limit`,
`label_value_length_limit`, `target_limit`. Все по умолчанию 0, то есть выключены. При превышении `sample_limit` scrape
считается неуспешным целиком, и `up` у target становится 0 — это громко, зато один сервис не утопит общий Prometheus.

Симптомы взрыва кардинальности: растёт `prometheus_tsdb_head_series`, память сервера и время запросов, дашборды
начинают упираться в timeout, а в приложении разрастается память клиентской библиотеки.

## Формат экспозиции

Приложение отдаёт текст по HTTP, обычно на `/metrics`:

```text
# HELP http_requests_total Total number of HTTP requests.
# TYPE http_requests_total counter
http_requests_total{method="GET",route="/api/orders/{id}",status="200"} 1027
http_requests_total{method="GET",route="/api/orders/{id}",status="500"} 3
# HELP http_request_duration_seconds HTTP request duration.
# TYPE http_request_duration_seconds histogram
http_request_duration_seconds_bucket{route="/api/orders/{id}",le="0.1"} 812
http_request_duration_seconds_bucket{route="/api/orders/{id}",le="0.5"} 1004
http_request_duration_seconds_bucket{route="/api/orders/{id}",le="1"} 1025
http_request_duration_seconds_bucket{route="/api/orders/{id}",le="+Inf"} 1030
http_request_duration_seconds_sum{route="/api/orders/{id}"} 131.7
http_request_duration_seconds_count{route="/api/orders/{id}"} 1030
# HELP queue_messages_ready Messages waiting in the queue.
# TYPE queue_messages_ready gauge
queue_messages_ready{queue="emails"} 42
```

- Bucket'ы кумулятивные: `le="0.5"` — число наблюдений не больше 0,5 с, включая попавшие в `le="0.1"`. Bucket
  `le="+Inf"` обязателен и равен `_count`.
- Строки одной метрики идут одной группой, `HELP` и `TYPE` — перед первым sample. Комбинация имени и labels уникальна.
- Timestamp в конце строки необязателен, и обычно его не пишут: время ставит Prometheus в момент scrape.
- С Prometheus 3.0 scrape падает, если target не прислал корректный `Content-Type`
  (`text/plain; version=0.0.4` для этого формата).

Кроме текстового формата есть OpenMetrics (`application/openmetrics-text`, добавляет exemplars и единицы) и protobuf.
Проверить вывод приложения можно линтером: `curl -s localhost:8080/metrics | promtool check metrics`.

## Инструментирование PHP

У Go- или Java-приложения метрики живут в памяти процесса, и `/metrics` отдаёт их оттуда. В PHP-FPM каждый запрос
обрабатывает отдельный процесс без общей памяти, а scrape попадает в случайный воркер. Счётчик в памяти процесса
бесполезен: нужно внешнее по отношению к запросу хранилище. Варианты:

| Подход | Где живут значения | Цена |
|---|---|---|
| Клиентская библиотека + APCu | shared memory одного пула FPM | CLI-процессы (queue worker, cron) этой памяти не видят; рестарт FPM обнуляет счётчики |
| Клиентская библиотека + Redis | Redis | сетевой вызов на каждое обновление; общий Redis на все pod'ы склеивает инстансы в один |
| Агрегатор рядом (StatsD → `statsd_exporter`) | отдельный процесс | приложение шлёт UDP и ничего не хранит; ещё один компонент в деплое |
| Метрики снаружи приложения | exporter'ы nginx, PHP-FPM, СУБД, брокера | нет бизнес-метрик и разбивки по маршрутам приложения |

Библиотека `promphp/prometheus_client_php` (требует PHP 8.2+) поддерживает адаптеры Redis, Predis, APCu (`APC` и
`APCng`), PDO и `InMemory`. Последний не хранит ничего между запросами и годится только для долгоживущего скрипта.
Для Redis README советует локальный экземпляр рядом с воркерами, а не общий на всё приложение.

```php
<?php

declare(strict_types=1);

use Prometheus\CollectorRegistry;
use Prometheus\RenderTextFormat;
use Prometheus\Storage\APCng;

$registry = new CollectorRegistry(new APCng());

$requests = $registry->getOrRegisterCounter('http', 'requests_total', 'Total number of HTTP requests.', ['method', 'route', 'status']);
$requests->inc(['GET', '/api/orders/{id}', '200']);

$duration = $registry->getOrRegisterHistogram(
    'http',
    'request_duration_seconds',
    'HTTP request duration.',
    ['route'],
    [0.05, 0.1, 0.25, 0.5, 1, 2.5, 5],
);
$duration->observe(0.137, ['/api/orders/{id}']);

header('Content-Type: ' . RenderTextFormat::MIME_TYPE);
echo (new RenderTextFormat())->render($registry->getMetricFamilySamples());
```

В реальном приложении запись метрик стоит в middleware (после ответа, с шаблоном маршрута вместо URL), а рендер —
в отдельном endpoint'е `/metrics`, закрытом от внешнего трафика.

На что смотреть при выборе:

- Очереди и cron. Воркер очереди — долгоживущий CLI-процесс: с APCu его метрики не попадут в `/metrics` FPM. Либо
  общее хранилище (Redis), либо отдельный порт экспозиции у воркера, либо итог задачи через Pushgateway.
- Смысл label `instance`. С APCu каждый pod отдаёт свои значения, и `rate()` корректно переживает его рестарт.
  С общим Redis все pod'ы отдают одни и те же числа: агрегировать по `instance` нельзя, иначе значения умножатся на
  число pod'ов.
- Summary в PHP-клиенте хранит сами наблюдения в окне — для горячего пути бери histogram.
- Первое, что стоит снять без кода: exporter PHP-FPM (активные и простаивающие процессы, очередь на accept) и access
  log веб-сервера. Это даёт RED на уровне сервиса; код инструментируют ради бизнес-метрик и разбивки по маршрутам.

## См. также

- [PromQL](../promql/index.md) — запросы, recording rules, типичные ошибки.
- [Alertmanager](../../alerting/alertmanager/index.md) — правила алертов и маршрутизация уведомлений.
- [Grafana](../../grafana/index.md) — дашборды поверх этих метрик.
- [Time-Series Databases](../../../../databases/time-series/index.md) — как устроено хранение временных рядов.
- [OpenTelemetry](../../tracing/opentelemetry/index.md) — альтернативный способ инструментирования с экспортом в
  Prometheus.

## Источники

- [Prometheus: Metric types](https://prometheus.io/docs/concepts/metric_types/)
- [Prometheus: Native histograms specification](https://prometheus.io/docs/specs/native_histograms/)
- [Prometheus: Histograms and summaries](https://prometheus.io/docs/practices/histograms/)
- [Prometheus: Configuration](https://prometheus.io/docs/prometheus/latest/configuration/configuration/)
- [Prometheus: Exposition formats](https://prometheus.io/docs/instrumenting/exposition_formats/)
- [Prometheus: Instrumentation](https://prometheus.io/docs/practices/instrumentation/) и
  [Metric and label naming](https://prometheus.io/docs/practices/naming/)
- [Prometheus: When to use the Pushgateway](https://prometheus.io/docs/practices/pushing/)
- [PromPHP/prometheus_client_php](https://github.com/PromPHP/prometheus_client_php)
