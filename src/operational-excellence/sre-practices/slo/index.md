# SLO и error budget

SLO превращает «сервис должен быть надёжным» в число, по которому принимают решения: катить релиз или чинить,
будить дежурного или завести тикет. Ниже — как выбрать SLI, посчитать бюджет ошибок, записать политику и настроить
алерты по скорости сгорания бюджета. Общий контекст SRE — на странице [SRE Practices](../index.md).

## SLI, SLO, SLA

- SLI — количественная мера одного аспекта качества сервиса. Рабочая форма из SRE Workbook — доля:
  `SLI = good events / valid events`, значение от 0 до 100%.
- SLO — целевое значение SLI за окно: «99,9% запросов за 28 дней успешны».
- SLA — договор с пользователем, в котором записаны последствия нарушения. Тест из SRE Book: спросить «что
  будет, если цель не выполнена?». Нет явных последствий (штраф, компенсация) — это SLO, а не SLA.

Внутренний SLO держат строже внешнего обещания: запас позволяет заметить хроническую проблему раньше клиента.

## Как выбрать SLI

Тип SLI зависит от типа компонента (таблица 2-1 SRE Workbook):

| Компонент | Что мерить |
|-----------|-----------|
| Request-driven (API, сайт) | availability, latency, quality |
| Pipeline (очереди, ETL, индексация) | freshness, correctness, coverage |
| Storage | durability |

Спецификация SLI отвечает на три вопроса: что считается valid event (обычно исключают health-check и запросы,
на которые сервис законно отвечает 4xx), что считается good (код не 5xx; ответ быстрее 500 мс) и где измеряем.
Источники по мере приближения к пользователю: логи приложения, метрики балансировщика, black-box проверки,
инструментирование клиента. Workbook в разобранном примере берёт метрики балансировщика: они видят запросы,
которые до приложения не дошли.

Latency тоже записывают как долю, а не как перцентиль: «99% запросов быстрее 900 мс». Тогда у SLI есть бюджет,
и его можно считать той же формулой (про сами перцентили —
[Percentiles](../../../fundamentals/performance/percentiles/index.md)).

### Request-based и window-based

- Request-based: доля хороших запросов среди всех за окно. Каждый запрос весит одинаково, ночной сбой при малом
  трафике почти не тратит бюджет.
- Window-based: окно режут на интервалы (например, по минуте), интервал хороший, если выполнил критерий
  («доля ошибок за минуту ниже 1%»); SLI — доля хороших интервалов. Каждая минута весит одинаково, независимо
  от трафика.

Request-based подходит сервисам с ровным трафиком и ближе к «сколько пользователей пострадало». Window-based
нужен там, где запросов мало или обещание сформулировано во времени («доступен 99,9% времени»), но он скрывает
глубину сбоя: минута с 2% ошибок и минута с 100% ошибок считаются одинаково плохими.

Окно бывает календарным (бюджет обнуляется 1-го числа) и скользящим. Workbook рекомендует скользящие четыре
недели как интервал общего назначения: в окне всегда одинаковое число выходных.

## Error budget

`error budget = (1 − SLO) × valid events за окно` — формула одна для обоих видов SLI, меняется только единица.

Во времени (window-based, окно 30 дней = 43 200 минут):

| SLO | Бюджет за 30 дней |
|-----|-------------------|
| 99% | 432 мин (7 ч 12 мин) |
| 99,5% | 216 мин |
| 99,9% | 43,2 мин |
| 99,95% | 21,6 мин |
| 99,99% | 4,32 мин |

В запросах (request-based). Сервис получил 12 000 000 запросов за 28 дней, SLO 99,9%:

```text
бюджет         = (1 − 0,999) × 12 000 000 = 12 000 неуспешных запросов
инцидент       = 25 мин × 300 запросов/мин × 40% ошибок = 3 000 ошибок
потрачено      = 3 000 / 12 000 = 25% бюджета
остаток        = 9 000 запросов
```

Один инцидент съел четверть месячного бюджета — по политике ниже это обязательный post-mortem.

## Error budget policy

SLO без записанных последствий ничего не меняет. Политика — короткий документ, согласованный с продуктом,
разработкой и эксплуатацией до того, как бюджет кончится. Скелет по примеру из приложения B SRE Workbook:

```markdown
# Error budget policy: <сервис>

## Цели
Защитить пользователей от повторяющихся нарушений SLO; дать стимул балансировать надёжность и фичи.
Политика не наказание за пропущенный SLO.

## Пока бюджет есть
Релизы идут по обычному процессу.

## Бюджет за 4 недели исчерпан
Останавливаем все изменения и релизы, кроме P0 и security-фиксов, пока сервис не вернётся в SLO.

## Разовые правила
- Инцидент съел > 20% бюджета за 4 недели → обязательный post-mortem минимум с одним P0 action item.
- Один класс сбоев съел > 20% бюджета за квартал → P0-задача в план следующего квартала.

## Исключения
Бюджет сожгла внешняя зависимость или ошибка классификации без влияния на пользователей — команда
продолжает фичи.

## Эскалация
Спор о подсчёте или о действиях решает <роль>.
```

Пороги 20% и заморозка «кроме P0 и security» — из примера Google; свои числа выбирают под сервис, но структура
«условие → действие → кто решает спор» должна остаться. Разбор по правилу 20% делают по шаблону
[post-mortem](../../incident-management/post-mortems/index.md).

## Алерты: multi-window multi-burn-rate

Burn rate — во сколько раз быстрее нормы сервис тратит бюджет. При burn rate 1 бюджет кончается ровно к концу
окна; для SLO 99,9% burn rate 10 означает 1% ошибок и исчерпание за 3 дня, burn rate 1000 — 100% ошибок и
43 минуты.

`доля сожжённого бюджета = burn rate × длина окна алерта / период SLO`

Проверка для первой строки таблицы: `14,4 × 1 ч / 720 ч = 2%`. Рекомендованные параметры (SRE Workbook,
глава 5, таблица для SLO 99,9% и периода 30 дней):

| Severity | Длинное окно | Короткое окно | Burn rate | Сожжено бюджета |
|----------|--------------|---------------|-----------|-----------------|
| Page | 1 ч | 5 мин | 14,4 | 2% |
| Page | 6 ч | 30 мин | 6 | 5% |
| Ticket | 3 дня | 6 ч | 1 | 10% |

Длинное окно даёт значимость (сгорела заметная доля бюджета), короткое (1/12 длинного) — быстрый сброс: алерт
гаснет вскоре после того, как ошибки прекратились. Условие срабатывания — оба окна выше порога.

Правила Prometheus для availability SLO 99,9% (порог — `burn rate × 0.001`):

```yaml
groups:
  - name: slo-checkout-availability
    rules:
      - record: job:slo_errors_per_request:ratio_rate5m
        expr: |
          sum by (job) (rate(http_requests_total{job="checkout", code=~"5.."}[5m]))
          /
          sum by (job) (rate(http_requests_total{job="checkout"}[5m]))
      - record: job:slo_errors_per_request:ratio_rate30m
        expr: |
          sum by (job) (rate(http_requests_total{job="checkout", code=~"5.."}[30m]))
          /
          sum by (job) (rate(http_requests_total{job="checkout"}[30m]))
      - record: job:slo_errors_per_request:ratio_rate1h
        expr: |
          sum by (job) (rate(http_requests_total{job="checkout", code=~"5.."}[1h]))
          /
          sum by (job) (rate(http_requests_total{job="checkout"}[1h]))
      - record: job:slo_errors_per_request:ratio_rate6h
        expr: |
          sum by (job) (rate(http_requests_total{job="checkout", code=~"5.."}[6h]))
          /
          sum by (job) (rate(http_requests_total{job="checkout"}[6h]))
      - record: job:slo_errors_per_request:ratio_rate3d
        expr: |
          sum by (job) (rate(http_requests_total{job="checkout", code=~"5.."}[3d]))
          /
          sum by (job) (rate(http_requests_total{job="checkout"}[3d]))
      - alert: CheckoutErrorBudgetFastBurn
        expr: |
          (
            job:slo_errors_per_request:ratio_rate1h{job="checkout"} > (14.4 * 0.001)
            and
            job:slo_errors_per_request:ratio_rate5m{job="checkout"} > (14.4 * 0.001)
          )
          or
          (
            job:slo_errors_per_request:ratio_rate6h{job="checkout"} > (6 * 0.001)
            and
            job:slo_errors_per_request:ratio_rate30m{job="checkout"} > (6 * 0.001)
          )
        labels:
          severity: page
      - alert: CheckoutErrorBudgetSlowBurn
        expr: |
          job:slo_errors_per_request:ratio_rate3d{job="checkout"} > 0.001
          and
          job:slo_errors_per_request:ratio_rate6h{job="checkout"} > 0.001
        labels:
          severity: ticket
```

Что здесь важно:

- Имена recording rules следуют соглашению Prometheus `level:metric:operations`; отношение делят после
  агрегации числителя и знаменателя по отдельности — усреднять готовые доли нельзя.
- В листинге самого Workbook у ticket-алерта есть ещё пара окон 24 ч / 2 ч с burn rate 3; в таблице её нет.
  Пример выше следует таблице.
- Для latency SLO числитель — бакет гистограммы: `rate(http_request_duration_seconds_bucket{le="0.5"}[5m])`
  делят на `rate(http_request_duration_seconds_count[5m])` и сравнивают `1 − доля` с порогом.
- Сервис с малым трафиком: при 10 запросах в час один сбой даёт 10% ошибок за час — для SLO 99,9% это burn
  rate 100 при пороге page-алерта 14,4, дежурного разбудит единственный неудачный запрос. Варианты Workbook:
  синтетический трафик, объединение мелких сервисов в один SLO, удлинение окна или снижение цели.

Маршрутизация по `severity` и общие правила алертинга —
[Alerting](../../../infrastructure/observability/alerting/index.md).

## Типичные ошибки

- SLO на всё подряд. SRE Book: SLO должно быть столько, чтобы покрыть ключевые свойства, и каждый надо уметь
  защитить. Симптом — десятки целей, по которым никто не принимает решений. Начинают с 1–3 SLI на
  пользовательский сценарий.
- Цель 100% или «всегда». Бюджет равен нулю, любой неудачный запрос — нарушение, и политика бюджета теряет
  смысл; SRE Book прямо советует избегать абсолютов — они нереалистичны и дороги.
- Цель срисована с текущих показателей без вопроса «а это устраивает пользователя?». Матрица решений Workbook:
  SLO выполняется, а пользователи недовольны — цель ужесточают; SLO нарушен, а пользователи довольны —
  ослабляют.
- SLO без последствий: дашборд есть, политики нет. Проверка — найти последнее решение, принятое по остатку
  бюджета.
- Перевыполнение. Пользователи привыкают к фактической надёжности, а не к заявленной; в Google ради этого
  устраивали плановые отключения Chubby.
- Алерт на мгновенную долю ошибок вместо burn rate: шумит на коротких всплесках и молчит при медленной утечке
  бюджета.

## Связанные страницы

- [DORA-метрики](../../dora-metrics/index.md) — скорость и нестабильность поставки; политика бюджета ошибок
  напрямую влияет на deployment frequency.
- [Value Stream Mapping](../../../engineering-practices/value-stream-mapping/index.md) — где искать причину,
  если релизы заморожены, а исправления идут долго.
- [PromQL](../../../infrastructure/observability/metrics/promql/index.md) — `rate`, агрегации, гистограммы.

## Источники

- [SRE Book, Service Level Objectives](https://sre.google/sre-book/service-level-objectives/)
- [SRE Workbook, Implementing SLOs](https://sre.google/workbook/implementing-slos/)
- [SRE Workbook, Alerting on SLOs](https://sre.google/workbook/alerting-on-slos/)
- [SRE Workbook, Example Error Budget Policy](https://sre.google/workbook/error-budget-policy/)
- [Google Cloud, Concepts in service monitoring](https://docs.cloud.google.com/stackdriver/docs/solutions/slo-monitoring)
- [Prometheus, Recording rules](https://prometheus.io/docs/practices/rules/)
