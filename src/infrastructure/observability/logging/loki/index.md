# Loki

Хранилище логов от Grafana Labs, устроенное как «Prometheus для логов»: индексируются только labels потока, а сами
строки лежат сжатыми чанками в объектном хранилище и при запросе читаются перебором. Отсюда низкая цена хранения и
главное требование — аккуратно выбирать labels. Сверено с документацией Loki 3.7; запросы со страницы проверены на
разбор в Loki 3.5.

## Модель

- Stream — последовательность строк с одним набором labels: `{namespace="shop", app="api", env="prod"}`.
- Индекс хранит только labels и ссылки на чанки. Содержимое строк не индексируется.
- Запрос выполняется в два шага: по labels выбираются потоки и их чанки за интервал, затем чанки распаковываются и
  фильтруются по тексту. Стоимость запроса — это объём данных выбранных потоков за выбранное время.

Сравнение с полнотекстовым поиском (Elasticsearch): запись и хранение в Loki заметно дешевле, зато нет быстрого
поиска «по всем логам за месяц»: запрос без узкого селектора и короткого интервала перебирает всё подряд. Loki хорош,
когда известно, где искать (сервис, окружение, время инцидента), и хуже подходит для аналитики по произвольным полям.

## Labels

Каждая уникальная комбинация значений labels — отдельный поток со своими чанками. Высокая кардинальность, по
документации, заставляет Loki строить огромный индекс и сбрасывать в хранилище тысячи крошечных чанков: дорожает и
запись, и любой запрос.

Правила выбора:

- Label описывает источник лога, а не его содержимое: `namespace`, `app`, `env`, `cluster`, `container`.
- Значения долгоживущие и из закрытого списка. Идентификаторы пользователя, заказа, запроса, trace id, IP — никогда.
- Своих labels — до 10–15 в сумме; лимит по умолчанию — 15 имён labels на поток.
- Уровень, имя исключения, текст сообщения в labels не нужны: поток и так сканируется фильтром строк.
- Динамические labels, извлекаемые из строки при сборе, опаснее статических: 4 значения `action` × 4 значения `status`
  уже дают 16 потоков, а добавленный `ip` умножает их на число клиентов.
- Строки внутри потока должны приходить по порядку времени (окно допуска по умолчанию — два часа). Источники,
  пишущие не по порядку, разводят по разным потокам label'ом.

Если label не задан, Loki сам пытается заполнить `service_name` из других labels (`app`, `container`, `job` и
других), а при неудаче ставит `unknown_service`.

### Structured metadata

Для высококардинальных полей, по которым приходится искать, есть structured metadata: пары «ключ — значение»,
приложенные к отдельной строке и не попадающие в индекс. Типичные кандидаты — `trace_id`, `user_id`, имя pod'а.

- Требования: схема v13 или новее и индекс `tsdb`; включается параметром `allow_structured_metadata` в
  `limits_config`. Для приёма логов по OTLP обязательна.
- В запросе работает как обычный label без парсера: `{app="api"} | trace_id="4bf92f…"`.
- Лимиты на строку по умолчанию: 64 КБ и 128 записей (`max_structured_metadata_size`,
  `max_structured_metadata_entries_count`); строка сверх лимита отклоняется с HTTP 400.
- Потоки по этим полям не выбираются: Loki всё равно читает чанки потока, но не тратит время на разбор JSON.

## LogQL: фильтры и парсеры

Запрос — селектор потоков и конвейер стадий через `|`.

```logql
{namespace="shop", app="api"} |= "timeout" != "healthcheck"
```

Селектор поддерживает `=`, `!=`, `=~`, `!~`; regex в селекторе заякорен целиком. Фильтры строк: `|=` содержит,
`!=` не содержит, `|~` совпадает с regex (RE2, не заякорен, регистр отключается префиксом `(?i)`), `!~` не совпадает.

```logql
{namespace="shop", app="api"} |~ "(?i)deadlock|lock wait"
```

Парсеры превращают строку в labels на время запроса. `json` раскладывает все поля (вложенные — через `_`):

```logql
{namespace="shop", app="api"} | json | level="error" | status >= 500
```

`logfmt` — для строк вида `key=value`; значения сравниваются как числа, длительности (`10s`, `300ms`) и размеры (`20KB`):

```logql
{namespace="shop", app="worker"} | logfmt | level="error" | duration > 10s
```

`pattern` — для неструктурированных строк вроде access log; `<_>` пропускает фрагмент. Читается проще, чем
`regexp` с именованными группами:

```logql
{namespace="shop", app="nginx"} | pattern `<ip> - <_> [<_>] "<method> <path> <_>" <status> <size>` | status >= 500
```

Оформление вывода — `line_format` с шаблоном Go и `keep` / `drop` для labels:

```logql
{namespace="shop", app="api"} | json | duration_ms > 1000
  | line_format "{{.duration_ms}}ms {{.method}} {{.route}} {{.trace_id}}"
```

Порядок стадий определяет скорость. Сначала максимально узкий селектор, затем фильтры строк (`|=` — самая дешёвая
операция), и только потом парсер и фильтры по извлечённым полям. Запрос `{app="api"} | json | level="error"` разбирает
JSON каждой строки; `{app="api"} |= "error" | json | level="error"` — только строк со словом `error`.

Строка, которую парсер не смог разобрать, не отбрасывается, а получает label `__error__`. Убрать такие строки —
`| __error__=""`, посчитать — метрикой:

```logql
sum by (app) (count_over_time({namespace="shop"} | json | __error__!="" [5m]))
```

## Метрики из логов

Агрегации по диапазону превращают поток строк в числовой ряд: `rate` (строк в секунду), `count_over_time`,
`bytes_rate`, `bytes_over_time`, `absent_over_time`. Поверх — те же `sum`, `avg`, `topk`, `by` / `without`, что в PromQL.

```logql
sum by (app) (rate({namespace="shop"} |= "error" [5m]))
```

`unwrap` берёт числовое поле как значение и открывает `sum_over_time`, `avg_over_time`, `max_over_time`,
`quantile_over_time`:

```logql
quantile_over_time(0.99, {namespace="shop", app="api"} | json | unwrap duration_ms [5m]) by (route)
```

Когда это уместно: разовый разбор, редкие события, поля, которых нет в метриках. Для постоянного дашборда и алертов
метрика в [Prometheus](../../metrics/prometheus/index.md) дешевле на порядки: запрос к логам каждый раз заново
читает и разбирает строки. Если запрос по логам нужен постоянно — это сигнал завести настоящую метрику в
приложении.

## Запросы для разбора инцидента

Какой сервис начал сыпать ошибками и когда:

```logql
sum by (app) (count_over_time({namespace="shop"} | json | level="error" [5m]))
```

Какие исключения дают основной объём:

```logql
topk(10, sum by (exception) (count_over_time({namespace="shop", app="api"} | json | level="error" [15m])))
```

На каких маршрутах ответы 5xx:

```logql
sum by (route) (count_over_time({namespace="shop", app="api"} | json | status >= 500 [5m]))
```

Доля ошибочных строк от всех:

```logql
sum(count_over_time({namespace="shop", app="api"} | json | level="error" [5m]))
  /
sum(count_over_time({namespace="shop", app="api"}[5m]))
```

Все записи одного запроса по trace id — по всем сервисам окружения. Первый вариант работает, если `trace_id` лежит
в structured metadata, второй — простым поиском подстроки:

```logql
{namespace="shop"} | trace_id="4bf92f3577b34da6a3ce929d0e0e4736"
```

```logql
{namespace="shop"} |= "4bf92f3577b34da6a3ce929d0e0e4736"
```

Сервис замолчал (логов нет десять минут) и кто внезапно стал писать слишком много:

```logql
absent_over_time({namespace="shop", app="api"}[10m])
```

```logql
sum by (app) (bytes_over_time({namespace="shop"}[1h]))
```

Обычный ход разбора: по графику метрик определить окно инцидента, сузить интервал до него, первым запросом найти
сервис, вторым — исключение, затем открыть сами строки и перейти по `trace_id` к соседним сервисам или в трейсы.

## Сбор логов

Promtail снят с поддержки: по документации, с 2 марта 2026 года он end of life, обновлений не будет. Замена —
Grafana Alloy; в его документации по миграции есть инструмент, который конвертирует конфигурацию Promtail в
конфигурацию Alloy одной командой.

Alloy собирается из компонентов, соединённых в конвейер. Минимальный вариант для файлов с JSON-логами:

```alloy
local.file_match "app" {
  path_targets = [
    {__path__ = "/var/log/app/*.log", app = "api", env = "prod"},
  ]
}

loki.source.file "app" {
  targets    = local.file_match.app.targets
  forward_to = [loki.process.app.receiver]
}

loki.process "app" {
  forward_to = [loki.write.default.receiver]

  stage.json {
    expressions = {
      level    = "",
      trace_id = "",
      user_id  = "",
    }
  }

  stage.labels {
    values = {
      level = "",
    }
  }

  stage.structured_metadata {
    values = {
      trace_id = "",
      user_id  = "",
    }
  }
}

loki.write "default" {
  endpoint {
    url = "http://loki:3100/loki/api/v1/push"
  }
}
```

Статические labels `app` и `env` задаются у цели. Из JSON извлекаются три поля: `level` становится label'ом (значений
мало, список закрыт), `trace_id` и `user_id` уходят в structured metadata. В `loki.process` есть также
`stage.multiline` (склейка многострочных stack trace по регулярному выражению первой строки), `stage.drop`,
`stage.timestamp`, `stage.cri` и `stage.docker` для разбора формата контейнерного рантайма.

Требование к приложению одно: писать по одной JSON-строке на событие с полями `level`, `message`, `trace_id` и
контекстом. Тогда `| json` в запросе работает без регулярных выражений, а многострочные исключения не разрываются.

## Диагностика

| Симптом | Вероятная причина | Что делать |
|---|---|---|
| Запросы медленные или упираются в лимиты | широкий селектор, длинный интервал, парсер до фильтра строк | сузить labels и время, поставить `\|=` перед парсером |
| Растёт число потоков, много мелких чанков | высококардинальный label | убрать label, перенести поле в structured metadata |
| Строки отклоняются при записи | нарушен порядок времени в потоке, превышены лимиты labels или structured metadata | развести источники по потокам, сверить `limits_config` |
| В результатах label `__error__` | строки не в том формате, что ждёт парсер | `\| __error__=""` или другой парсер для этого потока |
| Метрика из логов «тормозит» дашборд | каждый рендер заново читает логи | метрика в приложении вместо запроса к логам |

## См. также

- [Logging](../index.md) — принципы структурированного логирования.
- [PromQL](../../metrics/promql/index.md) — агрегации в LogQL повторяют его синтаксис.
- [Grafana](../../grafana/index.md) — Explore и панели логов.
- [Distributed Tracing](../../tracing/index.md) — куда вести по `trace_id`.

## Источники

- [Loki: Understand labels](https://grafana.com/docs/loki/latest/get-started/labels/)
- [Loki: Structured metadata](https://grafana.com/docs/loki/latest/get-started/labels/structured-metadata/)
- [Loki: Log queries](https://grafana.com/docs/loki/latest/query/log_queries/)
- [Loki: Metric queries](https://grafana.com/docs/loki/latest/query/metric_queries/)
- [Loki: Promtail (статус end of life)](https://grafana.com/docs/loki/latest/send-data/promtail/)
- [Alloy: loki.source.file](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.source.file/)
- [Alloy: loki.process](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.process/)
