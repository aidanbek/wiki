# Grafana

Слой визуализации поверх источников данных: [Prometheus](../metrics/prometheus/index.md) для метрик,
[Loki](../logging/loki/index.md) для логов, бэкенды трейсов. Своих данных Grafana почти не хранит — только дашборды,
аннотации и правила алертов. Страница о том, как собирать дашборды, которыми пользуются во время инцидента, и как
держать их в git. Сверено с документацией Grafana 13.4.

## Что класть на сервисный дашборд

Дашборд сервиса отвечает на вопрос «плохо ли сейчас пользователям и с какого момента». Основа — метод RED, а для
ресурсов под сервисом — USE. Four Golden Signals — это RED плюс saturation.

Раскладка сверху вниз, от симптомов к причинам:

1. Rate — запросы в секунду, с разбивкой по маршруту или коду ответа.
2. Errors — доля ошибок (не абсолютное число: 50 ошибок в секунду — это много или мало, зависит от трафика).
3. Duration — p50, p95, p99 на одном графике; среднее не показывает
   [хвост](../../../fundamentals/performance/tail-latency/index.md).
4. Saturation — то, что кончается первым: занятые воркеры к лимиту, пул соединений, длина очереди, CPU throttling.
5. Зависимости — latency и ошибки вызовов к БД, кэшу, брокеру, внешним API глазами этого сервиса.
6. Ресурсы (USE) — свёрнутая строка: CPU, память, диск, сеть по pod'ам.

Готовые запросы для каждого пункта — на странице [PromQL](../metrics/promql/index.md).

Иерархия вместо одного большого дашборда: обзорный (все сервисы, по строке RED на каждый) → сервисный → ресурсный, со
ссылками-переходами между уровнями, сохраняющими выбранное время и переменные. Алерт должен вести на тот дашборд, с
которого начинается разбор.

Оси нормализуют: CPU — в долях от лимита, а не в ядрах; ошибки — в долях от трафика. Иначе графики двух сервисов
разного размера нельзя сравнить.

## Переменные

Переменные превращают один дашборд в шаблон для всех окружений и сервисов — основное средство против размножения
копий. Типы: Query, Custom, Text box, Constant, Data source, Interval, Switch.

Query-переменная для Prometheus заполняется функциями `label_values(metric, label)`, `label_names()`, `metrics(regex)`
и `query_result(query)`. Переменные можно связывать: запрос одной ссылается на значение другой и перечитывается при
её изменении.

| Переменная | Запрос |
|---|---|
| `namespace` | `label_values(up, namespace)` |
| `job` | `label_values(up{namespace="$namespace"}, job)` |
| `instance` | `label_values(up{namespace="$namespace", job="$job"}, instance)` |

```promql
sum by (route) (rate(http_requests_total{namespace="$namespace", job="$job", instance=~"$instance"}[$__rate_interval]))
```

- У переменной с Multi-value или Include All в запросе нужен `=~`: для Prometheus Grafana подставляет выбранные
  значения как regex с альтернативами.
- `$__rate_interval` — окно для `rate()` и `increase()`, равное `max($__interval + scrape_interval, 4 * scrape_interval)`.
  Оно не становится меньше четырёх интервалов scrape при любом масштабе, поэтому график не распадается на дыры.
  Интервал scrape берётся из настроек data source (или Min step запроса) и должен совпадать с реальным
  `scrape_interval` в Prometheus, иначе `rate()` может вернуть пустоту.
- В recording rules и алертах `$__rate_interval` не используют: там окно фиксированное, например `[5m]`.
- Переменная типа Data source позволяет одним дашбордом смотреть в разные кластеры.

## Аннотации деплоев

Аннотация — вертикальная отметка на всех графиках дашборда. Отметка «выкатили версию X» отвечает на первый вопрос
любого разбора: что менялось перед тем, как стало плохо.

Способ первый — запись через HTTP API из шага деплоя в CI:

```bash
curl -sS -X POST "https://grafana.example.com/api/annotations" \
  -H "Authorization: Bearer $GRAFANA_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"time": 1765540800000, "tags": ["deploy", "api", "prod"], "text": "api v2.31.0"}'
```

Обязательно только `text`. `time` и `timeEnd` — миллисекунды с начала эпохи; `timeEnd` делает из точки интервал.
Без `dashboardUID` аннотация создаётся на уровне организации, и любой дашборд показывает её запросом аннотаций к
источнику `-- Grafana --` с фильтром по тегам (`deploy` и имя сервиса).

Способ второй — annotation query к источнику данных без записи в Grafana. Если приложение отдаёт info-метрику с
версией, запрос к Prometheus показывает моменты, когда версия сменилась:

```promql
changes(max by (job) (app_build_timestamp_seconds{job="$job"})[5m:]) > 0
```

Здесь `app_build_timestamp_seconds` — пример gauge со временем сборки; подойдёт любая метрика, значение которой
меняется при выкатке. Второй способ не требует доступа CI к Grafana и не теряет отметки при переезде Grafana.

Осторожно с публичными дашбордами: запрос аннотаций по тегам показывает аннотации со всех дашбордов организации.

## Grafana Alerting и Alertmanager

Правила алертов могут жить в двух местах, и это разные системы.

| | Grafana-managed rules | Правила в Prometheus + Alertmanager |
|---|---|---|
| Где вычисляются | в Grafana | в Prometheus (или Mimir, Loki) |
| Где хранятся | база Grafana | файлы правил, обычно в git |
| Источники данных | любые backend-источники, несколько в одном правиле | только свой |
| Состояния no data и error | настраиваются | нужно писать отдельные правила с `absent()` |
| Уведомления | встроенный Grafana Alertmanager: contact points и notification policies | [Alertmanager](../alerting/alertmanager/index.md) |
| Зависимость | алерты работают, пока жива Grafana и её база | Grafana для алертинга не нужна |

Что стоит знать:

- Документация Grafana рекомендует Grafana-managed rules как более функциональные. Правила Prometheus в интерфейсе
  Grafana доступны только на чтение; создавать и редактировать data source-managed rules можно для Mimir и Loki.
- Встроенный Grafana Alertmanager обрабатывает только Grafana-managed алерты. Их можно пересылать во внешний
  Alertmanager — тогда маршрутизация, группировка и silences остаются в одном месте для обоих типов правил.
- Выбор по существу. Если метрики в Prometheus, правила уже лежат в git рядом с recording rules и проверяются
  `promtool` — добавлять вторую систему правил незачем. Grafana Alerting нужен, когда условие алерта строится на
  источнике без своего механизма правил (SQL-база, Elasticsearch) или на нескольких источниках сразу.
- Две системы с пересекающимися правилами — худший вариант: дублирующиеся уведомления и два места, где нужно ставить
  silence на время работ.

## Dashboards as code

Дашборд — JSON-документ. Пока он существует только в базе Grafana, у него нет ревью, истории и способа переехать на
другой экземпляр. Базовый механизм — file provisioning: Grafana читает дашборды из каталога.

Файл `provisioning/dashboards/default.yaml`:

```yaml
apiVersion: 1

providers:
  - name: services
    orgId: 1
    type: file
    disableDeletion: true
    updateIntervalSeconds: 30
    allowUiUpdates: false
    options:
      path: /var/lib/grafana/dashboards
      foldersFromFilesStructure: true
```

Файл `provisioning/datasources/default.yaml`:

```yaml
apiVersion: 1

prune: true

datasources:
  - name: Prometheus
    type: prometheus
    uid: prometheus-main
    access: proxy
    url: http://prometheus:9090
    isDefault: true
    editable: false
    jsonData:
      httpMethod: POST
      prometheusType: Prometheus
  - name: Loki
    type: loki
    uid: loki-main
    access: proxy
    url: http://loki:3100
    editable: false
```

- `foldersFromFilesStructure: true` повторяет структуру каталогов в папках Grafana; вместе с ним нельзя задавать
  `folder` и `folderUid`.
- `allowUiUpdates: false` запрещает сохранять изменения из интерфейса: Grafana покажет диалог «Cannot save provisioned
  dashboard» и предложит экспортировать JSON. При `true` правка сохраняется в базу, но следующее обновление файла её
  затрёт.
- `disableDeletion: true` не даёт удалить дашборд, когда исчез его файл.
- Явный `uid` у data source — то, на что ссылаются панели в JSON. С автогенерированным uid дашборд не переносится
  между окружениями.
- `prune: true` удаляет источники, убранные из файла.

Рабочий процесс: дашборд правят в интерфейсе на тестовом экземпляре или в копии, экспортируют JSON, кладут в
репозиторий и проходят ревью. Следующая ступень — генерировать JSON из кода библиотекой, чтобы все сервисные дашборды
строились из одного шаблона. В документации Grafana также описаны Git Sync и другие as-code варианты (Terraform).

## Антипаттерны

- Стена графиков: сорок панелей без порядка. При инциденте нужны пять верхних, остальное — в свёрнутых строках или
  на отдельном дашборде.
- Копия дашборда на каждый сервис и окружение вместо переменных. Через полгода копии расходятся, и исправление
  запроса приходится вносить в двадцати местах.
- Среднее время ответа вместо перцентилей; усреднённые перцентили по инстансам.
- Абсолютные числа там, где нужна доля: «ошибок в секунду» без трафика рядом.
- Сырой counter на графике и `rate` с окном меньше интервала scrape — см.
  [типичные ошибки PromQL](../metrics/promql/index.md).
- Тяжёлые запросы с автообновлением раз в 5 секунд. Запрос, который выполняется дольше интервала обновления, выносят
  в recording rule.
- Запросы к логам в роли постоянных графиков: каждый рендер заново читает чанки Loki.
- Правки прямо в production-экземпляре без возврата в git; дашборды без владельца и описания, про которые никто не
  знает, верны ли они ещё.
- Разные единицы и масштабы на соседних панелях: секунды рядом с миллисекундами, CPU в ядрах рядом с долями.
- Дашборд в роли алерта: если за графиком надо следить глазами, чтобы заметить проблему, нужен
  [алерт](../alerting/index.md).

## См. также

- [PromQL](../metrics/promql/index.md) — запросы для панелей.
- [Alertmanager](../alerting/alertmanager/index.md) — правила алертов и маршрутизация.
- [Loki](../logging/loki/index.md) — LogQL для панелей логов и Explore.
- [Runbooks](../../../operational-excellence/incident-management/runbooks/index.md) — дашборд как первая ссылка в
  runbook.

## Источники

- [Grafana: Dashboard best practices](https://grafana.com/docs/grafana/latest/dashboards/build-dashboards/best-practices/)
- [Grafana: Provisioning](https://grafana.com/docs/grafana/latest/administration/provisioning/)
- [Grafana: Variables](https://grafana.com/docs/grafana/latest/dashboards/variables/add-template-variables/)
- [Grafana: Prometheus template variables](https://grafana.com/docs/grafana/latest/datasources/prometheus/template-variables/)
- [Grafana: Annotate visualizations](https://grafana.com/docs/grafana/latest/dashboards/build-dashboards/annotate-visualizations/)
  и [Annotations HTTP API](https://grafana.com/docs/grafana/latest/developers/http_api/annotations/)
- [Grafana: Data source-managed alert rules](https://grafana.com/docs/grafana/latest/alerting/alerting-rules/create-data-source-managed-rule/)
- [Grafana: Configure Alertmanagers](https://grafana.com/docs/grafana/latest/alerting/set-up/configure-alertmanager/)
