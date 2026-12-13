# Правила алертов и Alertmanager

В стеке Prometheus алертинг разделён на две части. Prometheus вычисляет правила и решает, что алерт активен.
Alertmanager получает активные алерты и решает, кому, когда и в каком виде слать уведомление: группирует,
подавляет, глушит, повторяет. Сверено с документацией Prometheus 3.17 и Alertmanager 0.35.

Страница про механику. Как выбирать пороги от целей надёжности (SLO, error budget, burn rate) — в разделе
[SRE Practices](../../../../operational-excellence/sre-practices/index.md).

## Правило алерта в Prometheus

```yaml
groups:
  - name: api_symptoms
    rules:
      - alert: ApiHighErrorRatio
        expr: |
          (
            sum by (job) (rate(http_requests_total{job="api", status=~"5.."}[5m]))
              /
            sum by (job) (rate(http_requests_total{job="api"}[5m]))
          ) > 0.05
          and
          sum by (job) (rate(http_requests_total{job="api"}[5m])) > 1
        for: 5m
        keep_firing_for: 5m
        labels:
          severity: page
          team: backend
        annotations:
          summary: 'Доля 5xx у {{ $labels.job }}: {{ $value | humanizePercentage }}'
          description: 'Больше 5% запросов завершаются ошибкой сервера дольше 5 минут.'
          runbook_url: https://runbooks.example.com/api-high-error-ratio
  - name: api_causes
    rules:
      - alert: TargetDown
        expr: up{job="api"} == 0
        for: 5m
        labels:
          severity: ticket
          team: backend
        annotations:
          summary: 'Не отвечает на scrape: {{ $labels.instance }}'
      - alert: TargetsAbsent
        expr: absent(up{job="api"})
        for: 10m
        labels:
          severity: page
          team: backend
        annotations:
          summary: 'У job api нет ни одного target: сломан service discovery или сервис удалён'
      - alert: DiskWillFillIn4Hours
        expr: |
          predict_linear(node_filesystem_avail_bytes{fstype!~"tmpfs|overlay"}[6h], 4 * 3600) < 0
        for: 30m
        labels:
          severity: ticket
          team: infra
        annotations:
          summary: 'Диск {{ $labels.mountpoint }} на {{ $labels.instance }} заполнится за 4 часа'
  - name: meta
    rules:
      - alert: Watchdog
        expr: vector(1)
        labels:
          severity: none
        annotations:
          summary: 'Всегда активный алерт: проверка, что цепочка доставки жива'
```

Как это работает:

- `expr` — любое выражение [PromQL](../../metrics/promql/index.md). Каждый элемент результата — отдельный алерт со
  своим набором labels. Пустой результат — алертов нет.
- `for` — сколько условие должно держаться непрерывно. До истечения алерт в состоянии pending, после — firing и
  уходит в Alertmanager. Без `for` алерт срабатывает на первом же вычислении. Одно вычисление без результата
  сбрасывает таймер, поэтому `for` — защита от коротких всплесков, а не от «мигающей» метрики.
- `keep_firing_for` — сколько держать алерт активным после того, как условие перестало выполняться. Убирает серии
  «сработал — закрылся — сработал» на границе порога.
- `labels` — то, по чему алерт маршрутизируется и группируется. `annotations` — текст для человека. В обоих работают
  шаблоны: `{{ $labels.<имя> }}`, `{{ $value }}`, `{{ $externalLabels }}`.
- Состояние видно в самой TSDB как series `ALERTS{alertname=…, alertstate="pending|firing"}` — по ней строят историю
  срабатываний.

Детали примера, которые стоит переносить в свои правила:

- Вторая половина `ApiHighErrorRatio` (`and … > 1`) отсекает ночной трафик в один запрос в минуту, где единственная
  ошибка даёт 100%.
- `TargetsAbsent`: если series исчезла совсем, выражение с порогом возвращает пустой результат, и алерт молча
  закрывается. Для каждого важного сигнала нужен парный алерт на отсутствие данных через `absent()`.
- В значение label нельзя подставлять `{{ $value }}`: набор labels — это идентичность алерта, и с каждым новым
  значением Alertmanager увидит новый алерт. Числа — только в annotations.
- `Watchdog` активен всегда. Его маршрутизируют во внешний сервис, который поднимает тревогу, когда сигналы перестали
  приходить. Иначе отказ самого Prometheus или Alertmanager выглядит как спокойная ночь.

Проверка: `promtool check rules alerts.rules.yml`. Срабатывание проверяется unit-тестом — `promtool test rules`
с входными series, ожидаемыми labels и annotations на заданной минуте.

## Симптомы и причины

Документация Prometheus формулирует коротко: алертить на симптомы, а причины искать по дашбордам.

- Симптом — то, что видит пользователь: доля ошибок, latency, устаревшие данные, растущая задержка обработки очереди.
  Алертят как можно выше по стеку и в одной точке: если latency высока на входе, пейдж от каждого нижележащего
  сервиса ничего не добавляет.
- Причина — упавший pod, загрузка CPU 90%, заполненный пул соединений. Причин много, они постоянно меняются, а
  часть из них пользователю не вредит: упал один pod из пяти — балансировщик справился.
- Алерты на причины оправданы, когда человек должен успеть вмешаться до симптома: диск заполнится через четыре часа,
  сертификат истекает через неделю, batch-задача не завершалась успешно дольше двух своих интервалов. Это заявка в
  рабочее время, а не пейдж.
- Метамониторинг — отдельная обязанность: Prometheus, Alertmanager и exporter'ы должны быть под наблюдением, в идеале
  ещё и внешней проверкой снаружи.

Раскладка примера: `ApiHighErrorRatio` — симптом, `severity: page`. `TargetDown` — причина, `severity: ticket`.
`DiskWillFillIn4Hours` — причина с запасом времени на реакцию.

## Алерт, по которому можно действовать

Проверочные вопросы к каждому правилу:

1. Что сделает человек, получив его в три часа ночи? Если «посмотрю утром» — это не `page`. Если «ничего» — правило
   надо удалить.
2. Понятно ли из уведомления, что сломано и где? В `summary` — сервис и текущее значение, а не «High error rate».
3. Есть ли ссылка на [runbook](../../../../operational-excellence/incident-management/runbooks/index.md) и дашборд?
   Annotation `runbook_url` — соглашение, которое стоит сделать обязательным для `severity: page`.
4. Есть ли у алерта владелец? Label `team` определяет маршрут; алерт без владельца попадает в общий канал, который
   никто не читает.
5. Порог взят из требований к сервису или «на глаз»? Запас на короткие всплески даёт `for`, а не заниженный порог.

Уровней серьёзности достаточно двух: `page` — будит [дежурного](../../../../operational-excellence/incident-management/on-call/index.md),
`ticket` — заявка или сообщение в канал. Третий уровень «на всякий случай» обычно превращается в поток, который
никто не читает.

Шум измеряется той же TSDB — сколько раз каждый алерт срабатывал за месяц:

```promql
sum by (alertname) (count_over_time(ALERTS{alertstate="firing"}[30d]))
```

Правила с вершины списка — первые кандидаты на пересмотр порога, увеличение `for` или удаление.

### Runbook к алерту: пример

Страница, на которую ведёт `runbook_url` правила `ApiHighErrorRatio` из примера выше. Имя файла совпадает с
именем алерта в kebab-case — тогда ссылку можно собирать шаблоном и проверять в CI, что у каждого правила с
`severity: page` файл существует.

````markdown
# ApiHighErrorRatio

Владелец: backend. Проверен: 2026-11-20 (учебная тревога).

## Что означает

Больше 5% запросов к `api` завершаются 5xx дольше 5 минут при трафике выше 1 rps.
Пользователи видят ошибки в каталоге и при оформлении заказа.

## Первые 5 минут

1. Подтвердить алерт в Alertmanager и написать в канал инцидентов «взял».
2. Дашборд API: ошибки по всем маршрутам или по одному? По всем pod или по части?
3. Был ли выкат за последний час?

   ```bash
   kubectl -n shop rollout history deployment/api | tail -n 3
   ```

   Выкат был и рост ошибок с ним совпадает — откат, шаг «Устранение», пункт 1. Причину ищут после.

## Диагностика

| Проверка | Запрос | Если да |
|----------|--------|---------|
| Ошибки на одном маршруте | `sum by (route) (rate(http_requests_total{job="api", status=~"5.."}[5m]))` | смотреть его зависимость: платёж, поиск |
| Pod перезапускаются | `kubectl -n shop get pods -l app=api` | `kubectl -n shop describe pod <pod>`: OOMKilled, пробы |
| Исчерпаны соединения с БД | `{namespace="shop", app="api"} \|= "SQLSTATE[08006]"` в Loki | пункт 2 |
| Недоступна внешняя зависимость | панель исходящих вызовов | пункт 3 |
| Одна ошибка даёт весь поток | Sentry, проект `api`, сортировка по частоте за 15 минут | пункт 1 или hotfix |

## Устранение

1. Откат выката: `kubectl -n shop rollout undo deployment/api`, затем
   `kubectl -n shop rollout status deployment/api`. Если выкат включал миграцию БД — сначала прочитать
   раздел «Откат» в описании релиза.
2. Соединения с БД: найти, кто их держит (`pg_stat_activity` по `state` и `application_name`), завершить
   сессии `idle in transaction` старше 5 минут, перезапустить воркер, который их открыл.
3. Внешняя зависимость: включить флаг деградации `checkout.payment_fallback`, сообщить в поддержку,
   открыть обращение у провайдера.

## Проверка

Доля 5xx ниже 1% в течение 10 минут; алерт перешёл в resolved сам, без silence.

## Эскалация

Нет улучшения за 20 минут или причина не найдена — звонить второму дежурному, объявить инцидент.

## После

Задача на post-mortem, если алерт горел дольше 15 минут. Шаг, которого не хватило в этом документе,
дописать в тот же день.
````

Пример условный: namespace, имена флага и проекта выдуманы, команды не запускались. Что делает такой документ
рабочим:

- Он привязан к одному алерту и начинается с действий, а не с описания архитектуры. Общий документ «что делать,
  если API плохо» в три часа ночи не читают.
- Первым идёт самое вероятное и самое дешёвое действие (откат недавнего выката), а не полное дерево диагностики.
- Каждая проверка — готовый запрос или команда, которую копируют. Формулировка «проверьте базу данных» —
  признак того, что автор сам не проходил этот путь.
- Есть критерий «починили» и порог эскалации во времени: дежурный не должен решать сам, когда пора будить
  второго.
- Есть дата последней проверки. Runbook, который не открывали полгода, сверяют на учебной тревоге или
  удаляют вместе с алертом.
- Шаги, которые всегда выполняются одинаково и без решения человека, — кандидаты в автоматизацию; после неё
  алерт должен срабатывать, только если автоматика не справилась.

## Alertmanager: маршрутизация

```yaml
global:
  resolve_timeout: 5m

route:
  receiver: team-chat
  group_by: [alertname, job]
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h
  routes:
    - matchers:
        - alertname = "Watchdog"
      receiver: deadman
      group_wait: 0s
      repeat_interval: 5m
    - matchers:
        - severity = "page"
      receiver: oncall-pager
      repeat_interval: 1h
    - matchers:
        - severity = "ticket"
      receiver: team-chat
      mute_time_intervals: [outside-working-hours]

inhibit_rules:
  - source_matchers:
      - alertname = "TargetsAbsent"
    target_matchers:
      - alertname =~ "ApiHighErrorRatio|ApiHighLatencyP99|TargetDown"
    equal: [job]
  - source_matchers:
      - severity = "page"
    target_matchers:
      - severity = "ticket"
    equal: [alertname, job]

time_intervals:
  - name: outside-working-hours
    time_intervals:
      - weekdays: ["saturday", "sunday"]
      - weekdays: ["monday:friday"]
        times:
          - start_time: "00:00"
            end_time: "09:00"
          - start_time: "19:00"
            end_time: "24:00"
        location: Europe/Berlin

receivers:
  - name: oncall-pager
    pagerduty_configs:
      - routing_key_file: /etc/alertmanager/secrets/pagerduty-routing-key
  - name: team-chat
    slack_configs:
      - api_url_file: /etc/alertmanager/secrets/slack-webhook-url
        channel: "#alerts-backend"
        send_resolved: true
  - name: deadman
    webhook_configs:
      - url: https://deadman.example.com/ping/alertmanager
```

Маршруты образуют дерево. Алерт входит в корень и спускается в первый дочерний узел, чьи `matchers` совпали; с
`continue: true` проверка продолжается по следующим соседям. Не совпал ни один — алерт остаётся на родителе, поэтому
у корня `matchers` быть не может, а `receiver` обязателен. Дочерние узлы наследуют `receiver`, `group_by` и три
таймера; `mute_time_intervals` и `active_time_intervals` не наследуются.

Поля `match` и `match_re` устарели — вместо них список `matchers`.

## Группировка и таймеры

Алерты одного маршрута с одинаковыми значениями labels из `group_by` попадают в одно уведомление. При падении базы
сто алертов с сотни инстансов приходят одним сообщением.

| Параметр | По умолчанию | Смысл |
|---|---|---|
| `group_wait` | 30s | сколько ждать после первого алерта новой группы, чтобы собрать остальные |
| `group_interval` | 5m | как часто слать обновление, если состав группы изменился |
| `repeat_interval` | 4h | через сколько повторять уведомление о группе, в которой ничего не изменилось |

- `group_by: ['...']` выключает группировку: каждый алерт — отдельное сообщение. Почти всегда это ошибка.
- Слишком широкая группировка (только `alertname`) склеивает несвязанные сервисы в одно сообщение; слишком узкая
  (`instance`) возвращает поток уведомлений.
- Самое раннее уведомление приходит через `for` + интервал вычисления правил + `group_wait`. Для `page` на полный
  отказ это может быть существенно: `for: 5m` — пять минут, в которые дежурный ещё не знает о проблеме.
- `send_resolved` по умолчанию `true` у PagerDuty, Telegram, webhook и `false` у Slack и e-mail.

## Inhibition

Inhibition подавляет уведомления об алертах-следствиях, пока активен алерт-источник. Правило читается так: если
активен алерт, подходящий под `source_matchers`, не уведомлять об алертах, подходящих под `target_matchers`, у которых
совпадают значения labels из `equal`.

В примере два правила. Первое: когда у job пропали все targets, алерты на ошибки, latency и отдельные инстансы
этого job не шлются. Второе: `page` глушит `ticket` с тем же именем и job (схема «warning и critical на одной метрике»).

Ловушка: отсутствующий label и пустое значение считаются равными. Если ни у источника, ни у цели нет label из `equal`,
правило сработает — и один алерт подавит все остальные алерты с подходящими `target_matchers`. Label из `equal`
должен присутствовать у обеих сторон.

## Silences

Silence — временное заглушение по matchers, созданное руками (UI или `amtool`) на плановые работы или на время
известной проблемы. В конфиге не хранится и истекает само.

```bash
amtool silence add alertname=TargetDown job=api
amtool silence query job=api
amtool silence expire b3ede22e-ca14-4aa0-932c-ca2f3445f926
amtool config routes test --config.file=alertmanager.yml --tree severity=page team=backend
amtool check-config alertmanager.yml
```

- Silence — на разовое событие с известным концом. Повторяющееся расписание (ночью и в выходные `ticket` не шлём) —
  это `time_intervals` и `mute_time_intervals` в конфиге.
- Silence без понятного срока и комментария через месяц превращается в вопрос «почему нас не разбудили». Ставь
  короткий срок и продлевай; в конфиге `amtool` есть `comment_required: true`, который не даёт создать silence без
  комментария.
- `amtool config routes test` показывает, в какой receiver попадёт алерт с заданными labels, — дешёвый способ
  проверить дерево маршрутов до выкатки.

## Отказоустойчивость

- Alertmanager запускают кластером из нескольких экземпляров; они обмениваются состоянием уведомлений и silences
  (нужны и TCP, и UDP между узлами).
- Prometheus должен знать адреса всех экземпляров и слать алерты каждому. Балансировщик между Prometheus и
  Alertmanager ставить нельзя: дедупликация рассчитана на то, что каждый экземпляр получил каждый алерт.
- `resolve_timeout` (5m) на алерты из Prometheus не влияет: он всегда присылает время окончания сам. Параметр
  действует только для источников, которые его не шлют.

## См. также

- [Alerting](../index.md) — обзор и принципы.
- [PromQL](../../metrics/promql/index.md) — выражения для правил.
- [Grafana](../../grafana/index.md) — Grafana Alerting как альтернатива правилам Prometheus.
- [On-Call](../../../../operational-excellence/incident-management/on-call/index.md) и
  [Runbooks](../../../../operational-excellence/incident-management/runbooks/index.md) — что происходит после
  уведомления.

## Источники

- [Prometheus: Alerting rules](https://prometheus.io/docs/prometheus/latest/configuration/alerting_rules/)
- [Prometheus: Alerting best practices](https://prometheus.io/docs/practices/alerting/)
- [Alertmanager: Configuration](https://prometheus.io/docs/alerting/latest/configuration/)
- [Alertmanager: Concepts](https://prometheus.io/docs/alerting/latest/alertmanager/)
- [Alertmanager README: amtool, high availability](https://github.com/prometheus/alertmanager/blob/main/README.md)
