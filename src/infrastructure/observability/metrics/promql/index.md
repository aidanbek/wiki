# PromQL

Язык запросов [Prometheus](../prometheus/index.md). Справочник по тому, что нужно каждый день: типы выражений, `rate`,
агрегации, перцентили из гистограмм, соединение метрик, запросы RED и USE, recording rules. Сверено с документацией
Prometheus 3.17; все запросы и файлы правил со страницы проверены `promtool` 3.11.

## Типы выражений

- Instant vector — по одному sample на series на момент вычисления: `http_requests_total{job="api"}`.
- Range vector — окно samples на series: `http_requests_total{job="api"}[5m]`. Нарисовать его нельзя, он существует
  как аргумент функций (`rate`, `increase`, `*_over_time`).
- Scalar — число.

Matchers в фигурных скобках: `=`, `!=`, `=~`, `!~`. Regex всегда заякорен целиком: `status=~"5.."` совпадает с `503`,
но не с `1503`. Модификатор `offset 1w` сдвигает выборку в прошлое, `@ <timestamp>` фиксирует момент.

## rate, irate, increase

Все три работают только с counter и принимают range vector.

| Функция | Что считает | Для чего |
|---|---|---|
| `rate(v[5m])` | средний прирост в секунду за окно | алерты, recording rules, большинство графиков |
| `irate(v[5m])` | прирост в секунду по двум последним точкам окна | графики быстро меняющихся счётчиков при крупном масштабе |
| `increase(v[1h])` | прирост за окно; то же, что `rate` × длина окна в секундах | «сколько событий за час» |

Что нужно помнить:

- Сброс счётчика (рестарт процесса) функции распознают по уменьшению значения и компенсируют.
- Результат экстраполируется до границ окна, поэтому `increase` от целочисленного счётчика возвращает дробные числа:
  3 ошибки за час могут показаться как 3,05. Это свойство оценки, а не потерянные данные.
- Окно должно вмещать хотя бы два samples, на практике — не меньше четырёх интервалов scrape: при `scrape_interval`
  30s окно `[1m]` даёт дыры после одного пропущенного scrape, `[2m]` — уже нет. В Grafana для этого есть переменная
  `$__rate_interval` (см. [Grafana](../../grafana/index.md)); в правилах окно пишут числом.
- `irate` для алертов не годится: один всплеск между двумя scrape'ами включает и выключает условие.
- Для gauge свои функции: `delta()`, `deriv()`, `avg_over_time()`, `max_over_time()`, `predict_linear()`.

## Агрегации

```promql
sum by (job, route) (rate(http_requests_total[5m]))
```

```promql
sum without (instance, pod) (rate(http_requests_total[5m]))
```

`by` оставляет только перечисленные labels, `without` убирает перечисленные и сохраняет остальные. В общих правилах
удобнее `without`: добавленный позже label (`region`, `version`) не потеряется молча.

Операторы: `sum`, `avg`, `min`, `max`, `count`, `group`, `stddev`, `stdvar`, `topk`, `bottomk`, `quantile`,
`count_values`. `limitk` и `limit_ratio` экспериментальные и включаются флагом
`--enable-feature=promql-experimental-functions`.

Оператор `quantile(0.95, …)` считает квантиль по значениям разных series в один момент (например, по загрузке CPU
всех узлов). К перцентилю latency он отношения не имеет — для него нужен `histogram_quantile`.

## histogram_quantile

```promql
histogram_quantile(0.95, sum by (job, le) (rate(http_request_duration_seconds_bucket[5m])))
```

Читается изнутри наружу: `rate` превращает кумулятивные счётчики bucket'ов в скорость попаданий за окно, `sum by
(job, le)` складывает bucket'ы всех инстансов (label `le` терять нельзя), `histogram_quantile` находит bucket, в
который попадает нужный ранг, и линейно интерполирует внутри него.

Разбор на числах. Bucket'ы (кумулятивно): `le=0.05` — 24054, `0.1` — 33444, `0.2` — 100392, `0.5` — 129389, `1` —
133988, `+Inf` — 144320.

- p50: ранг 0,5 × 144320 = 72160 попадает в bucket (0.1; 0.2]. Доля внутри bucket'а:
  (72160 − 33444) / (100392 − 33444) = 0,578. Ответ: 0,1 + 0,1 × 0,578 = 0,158 с.
- p90: ранг 129888 попадает в (0.5; 1]. (129888 − 129389) / (133988 − 129389) = 0,109. Ответ: 0,554 с.
- p95: ранг 137104 больше 133988 — это bucket `+Inf`. Функция возвращает верхнюю границу предпоследнего bucket'а: 1 с.

Отсюда практические выводы:

- Перцентиль, равный последней конечной границе (ровно 1, ровно 10), означает «больше, чем умеет измерять
  гистограмма». Добавь bucket'ы выше.
- Предполагается, что наблюдения распределены внутри bucket'а равномерно. При bucket'е (0.5; 1] ответ 0,554 может
  соответствовать реальным 0,51 или 0,95. Точность равна ширине bucket'а.
- `NaN` получается, если за окно не было наблюдений или нет bucket'а `+Inf`.

Для native histograms суффикса `_bucket` и label `le` нет:

```promql
histogram_quantile(0.99, sum by (job) (rate(http_request_duration_seconds[5m])))
```

Среднее время ответа и доля запросов быстрее порога считаются без `histogram_quantile`:

```promql
sum by (job) (rate(http_request_duration_seconds_sum[5m]))
  /
sum by (job) (rate(http_request_duration_seconds_count[5m]))
```

```promql
sum by (job) (rate(http_request_duration_seconds_bucket{le="0.5"}[5m]))
  /
sum by (job) (rate(http_request_duration_seconds_count[5m]))
```

Второй запрос — доля запросов не медленнее 0,5 с. Он точный (если граница `0.5` есть среди bucket'ов), складывается
между инстансами и окнами и потому удобнее перцентиля в роли SLI.

## Соединение метрик

Бинарная операция между векторами сопоставляет series с одинаковыми наборами labels. `on (…)` ограничивает
сравнение перечисленными labels, `ignoring (…)` исключает перечисленные. Если с одной стороны на ключ приходится
несколько series, нужен `group_left` (много слева) или `group_right` (много справа); в скобках после него — labels,
которые надо перенести со стороны «один».

```promql
sum by (job, version) (
  rate(http_requests_total[5m])
    * on (job, instance) group_left (version)
  app_build_info
)
```

`app_build_info` — info-метрика со значением 1 и labels вроде `version`. Умножение на неё не меняет числа, но
приклеивает `version` к каждой series: получается RPS по версиям без label `version` на всех метриках приложения.

Логические операторы работают как фильтры: `a and on (instance) b` оставляет series из `a`, у которых есть пара в `b`;
`a unless b` — у которых пары нет; `a or b` — объединение.

Ошибка `many-to-many matching not allowed` значит, что ключ из `on (…)` не уникален ни с одной стороны: агрегируй
одну из сторон до этого ключа. Пустой результат деления чаще всего означает, что наборы labels у сторон не совпали.

## RED: запросы для сервиса

Rate — запросы в секунду:

```promql
sum by (job) (rate(http_requests_total[5m]))
```

Errors — доля ответов 5xx:

```promql
sum by (job) (rate(http_requests_total{status=~"5.."}[5m]))
  /
sum by (job) (rate(http_requests_total[5m]))
```

Duration — p95 и p99 через `histogram_quantile`, как выше. Сравнение с прошлой неделей:

```promql
sum(rate(http_requests_total[5m])) / sum(rate(http_requests_total[5m] offset 1w))
```

Если серии с ошибками не существует, пока ошибок не было, доля ошибок даёт пустой результат вместо нуля. Лечится на
стороне приложения: инициализируй счётчики известных комбинаций labels нулём.

## USE: запросы для ресурсов

Utilization CPU по узлам (метрики node_exporter):

```promql
1 - avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m]))
```

Saturation CPU — load average на ядро; устойчиво больше 1 означает очередь на процессор:

```promql
node_load1 / on (instance) count by (instance) (node_cpu_seconds_total{mode="idle"})
```

`on (instance)` здесь обязателен: у `node_load1` есть ещё label `job`, а у результата `count by (instance)` его нет.

Utilization памяти:

```promql
1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes
```

Доля времени, когда диск был занят вводом-выводом:

```promql
rate(node_disk_io_time_seconds_total[5m])
```

Saturation контейнера — доля периодов CFS с throttling (cAdvisor). Именно она, а не средний CPU, объясняет
[tail latency](../../../../fundamentals/performance/tail-latency/index.md) при «низкой» загрузке:

```promql
sum by (namespace, pod) (rate(container_cpu_cfs_throttled_periods_total[5m]))
  /
sum by (namespace, pod) (rate(container_cpu_cfs_periods_total[5m]))
```

Saturation пула воркеров — занятые процессы к лимиту, с максимумом за окно, потому что gauge между scrape'ами не
виден (имена метрик зависят от exporter'а):

```promql
max_over_time(php_fpm_active_processes[5m]) / php_fpm_total_processes
```

Давность последнего успешного запуска batch-задачи:

```promql
time() - max by (job) (batch_last_success_timestamp_seconds) > 2 * 3600
```

## Recording rules

Recording rule вычисляет выражение по расписанию и сохраняет результат как новую series. Нужен, когда запрос тяжёлый
и повторяется (дашборд, алерт, SLO) или когда одна и та же агрегация нужна в нескольких местах и должна считаться
одинаково. Соглашение об именах — `level:metric:operations`: уровень агрегации (оставшиеся labels), исходная метрика
(у counter под `rate` убирают `_total`), применённые операции.

```yaml
groups:
  - name: http_red
    interval: 30s
    rules:
      - record: job_route:http_requests:rate5m
        expr: sum by (job, route) (rate(http_requests_total[5m]))
      - record: job:http_requests:rate5m
        expr: sum by (job) (job_route:http_requests:rate5m)
      - record: job:http_requests_errors:rate5m
        expr: sum by (job) (rate(http_requests_total{status=~"5.."}[5m]))
      - record: job:http_requests_errors:ratio_rate5m
        expr: job:http_requests_errors:rate5m / job:http_requests:rate5m
      - record: job_le:http_request_duration_seconds_bucket:rate5m
        expr: sum by (job, le) (rate(http_request_duration_seconds_bucket[5m]))
      - record: job:http_request_duration_seconds:p99_5m
        expr: histogram_quantile(0.99, job_le:http_request_duration_seconds_bucket:rate5m)
```

- Правила группы выполняются последовательно с одним временем вычисления, поэтому следующее правило может читать
  результат предыдущего. Между группами порядка нет.
- `interval` по умолчанию равен `global.evaluation_interval` (1m). `limit` на группу ограничивает число series от
  одного правила: при превышении результат правила отбрасывается целиком.
- Доли агрегируют через числитель и знаменатель: сначала суммы, потом деление. Среднее от долей и среднее от
  средних статистически неверны.
- Сохраняй bucket'ы (`job_le:…_bucket:rate5m`), а перцентиль считай поверх них. Из сохранённого p99 нельзя получить
  ни p95, ни p99 за другой период, ни p99 по нескольким сервисам.

```bash
promtool check rules recording.rules.yml
```

Команда возвращает код 0 и число найденных правил либо 1 и ошибки разбора. Логику правил проверяют unit-тестами:
`promtool test rules tests.yml` с входными series и ожидаемыми значениями.

## Типичные ошибки

| Ошибка | Симптом | Как правильно |
|---|---|---|
| `rate()` от gauge | бессмысленные всплески: каждое уменьшение значения принято за сброс счётчика | `delta()`, `deriv()`, `avg_over_time()` |
| `rate(sum(…)[5m:])` — сумма до `rate` | ложные пики при рестарте любого инстанса: в сумме сброс одного счётчика не распознаётся | сначала `rate`, потом `sum` |
| `avg()` от готовых перцентилей (summary, сохранённый p99) | число, не являющееся перцентилем; хвост медленного инстанса растворяется | агрегировать bucket'ы, затем `histogram_quantile` |
| `sum by (job)` без `le` перед `histogram_quantile` | пустой результат или ошибка | `sum by (job, le)` |
| Сырой counter на графике | вечно растущая линия с зубцами рестартов | `rate()` или `increase()` |
| Окно `rate` меньше двух интервалов scrape | пустой график или дыры | окно от четырёх интервалов scrape, в Grafana — `$__rate_interval` |
| `increase()` ждут целым числом | «2,03 ошибки» | это экстраполяция; для точного счёта событий нужны логи |
| Деление метрик с разными labels | пустой результат | `on (…)` / `ignoring (…)`, при необходимости `group_left` |
| Перцентиль за сутки как среднее от пятиминутных | заниженный хвост | `histogram_quantile` с `rate(…[1d])` по bucket'ам |

## См. также

- [Prometheus](../prometheus/index.md) — модель данных, типы метрик, кардинальность.
- [Alertmanager](../../alerting/alertmanager/index.md) — те же выражения в правилах алертов.
- [Percentiles](../../../../fundamentals/performance/percentiles/index.md) — почему перцентили нельзя усреднять.
- [SRE Practices](../../../../operational-excellence/sre-practices/index.md) — SLI и SLO, для которых эти запросы
  служат источником.

## Источники

- [Prometheus: Query functions](https://prometheus.io/docs/prometheus/latest/querying/functions/)
- [Prometheus: Operators](https://prometheus.io/docs/prometheus/latest/querying/operators/)
- [Prometheus: Recording rules (configuration)](https://prometheus.io/docs/prometheus/latest/configuration/recording_rules/)
- [Prometheus: Recording rules (best practices)](https://prometheus.io/docs/practices/rules/)
- [Prometheus: Histograms and summaries](https://prometheus.io/docs/practices/histograms/)
- [Grafana: Prometheus template variables](https://grafana.com/docs/grafana/latest/datasources/prometheus/template-variables/)
