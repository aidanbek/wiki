# DORA-метрики

Метрики производительности поставки ПО из исследовательской программы DORA (DevOps Research and Assessment).
Отвечают на два вопроса: как быстро изменение доходит до пользователя и как часто поставка ломает прод.
На декабрь 2026 года dora.dev описывает модель из пяти метрик; последний годовой отчёт в списке на сайте —
2025 («State of AI-assisted Software Development»).

## Состав и определения

Определения — с dora.dev (страница обновлена в январе 2026).

| Фактор | Метрика | Определение |
|--------|---------|-------------|
| Throughput | Change lead time | время от коммита в систему контроля версий до развёртывания в production |
| Throughput | Deployment frequency | число развёртываний за период или время между развёртываниями |
| Throughput | Failed deployment recovery time | время восстановления после развёртывания, которое сломалось и потребовало немедленного вмешательства |
| Instability | Change fail rate | доля развёртываний, после которых потребовалось немедленное вмешательство |
| Instability | Deployment rework rate | доля незапланированных развёртываний, выполненных из-за инцидента в production |

Как модель менялась (по странице истории на dora.dev):

- 2014–2015 — четыре метрики, деление на throughput (deployment frequency, lead time) и stability (MTTR,
  change fail rate).
- 2018 — добавлена availability, с 2021 расширена до reliability (операционная производительность).
- 2023 — MTTR заменён на failed deployment recovery time: считается только восстановление после сбоя,
  вызванного изменением в production, а не после любого инцидента.
- 2024 — добавлена пятая метрика deployment rework rate; recovery time перенесён в фактор throughput, а
  instability составили change fail rate и rework rate.

Практическое следствие: старое «MTTR по всем инцидентам» и новое recovery time — разные числа, сравнивать их
между собой и с отчётами разных лет нельзя.

## Числовой пример

Сервис за месяц (22 рабочих дня): 44 развёртывания в production. Три из них потребовали отката или hotfix,
восстановление заняло 18 минут, 35 минут и 2 часа 10 минут. Ещё 2 развёртывания были внеплановыми
исправлениями после инцидентов. Время от коммита до продакшена по 44 изменениям — медиана 26 часов.

```text
deployment frequency            = 44 / 22            = 2 в рабочий день
change lead time (медиана)      = 26 ч
change fail rate                = 3 / 44             = 6,8%
failed deployment recovery time = медиана(18, 35, 130 мин) = 35 мин
deployment rework rate          = 2 / 44             = 4,5%
```

Для времени берут медиану: одно зависшее изменение с lead time в три недели не должно двигать показатель.

## Как измерять

Минимальный набор данных — три журнала:

1. Развёртывания в production: время, версия (SHA), статус, признак «внеплановое из-за инцидента».
2. Коммиты и merge request, попавшие в каждое развёртывание: время коммита (или merge).
3. Сбои после развёртываний: какое развёртывание сломалось, когда началось вмешательство и когда сервис
   восстановлен. Источник — трекер инцидентов или метка на откате и hotfix.

Сложнее всего третий журнал: связь «инцидент → развёртывание» почти всегда проставляется вручную. Без неё
change fail rate превращается в «инциденты на развёртывание», а recovery time — в общий MTTR.

### GitLab

В GitLab DORA-метрики встроены, но только на тарифе Ultimate, и определения отличаются от dora.dev:

| Метрика GitLab | Как считается | Отличие от dora.dev |
|----------------|---------------|---------------------|
| `deployment_frequency` | успешные развёртывания (`status = success`) в окружения production-tier, среднее в день | среднее, а не медиана |
| `lead_time_for_changes` | медиана секунд от merge MR до развёртывания в production | отсчёт от merge, а не от коммита: время в ревью не входит |
| `time_to_restore_service` | медиана времени, пока инцидент был открыт | все инциденты считаются продовыми, связи с развёртыванием нет |
| `change_failure_rate` | число инцидентов / число развёртываний в production | инциденты-дубли считаются отдельно |

Условия, без которых данных не будет: развёртывание должно создавать запись deployment (job с `environment`
уровня production); при pull-based развёртывании через агента записи не создаются — их добавляют через
Deployments API. Инциденты — собственные GitLab incidents либо внешние через webhook PagerDuty или HTTP
alerting-интеграцию.

Запрос к REST API (проект или группа: `/projects/:id/dora/metrics`, `/groups/:id/dora/metrics`):

```shell
curl --request GET \
  --header "PRIVATE-TOKEN: <your_access_token>" \
  --url "https://gitlab.example.com/api/v4/projects/1/dora/metrics?metric=lead_time_for_changes&start_date=2026-11-01&end_date=2026-11-30&interval=monthly"
```

Параметр `metric` принимает `deployment_frequency`, `lead_time_for_changes`, `time_to_restore_service`,
`change_failure_rate`; `interval` — `daily` (по умолчанию), `monthly`, `all`; без дат берутся последние три
месяца. Для `monthly` и `all` API отдаёт медиану дневных медиан — значение приблизительное. Deployment rework
rate в этом API нет.

Без Ultimate те же числа собирают из Deployments API и трекера: lead time до merge-коммита даёт value stream
analytics (стадия Staging — от merge до первого развёртывания в production, доступна и на Free).
Настройка окружений и job развёртывания —
[GitLab CI](../../tools-and-setup/ci-cd/gitlab-ci/index.md).
См. также: [DORA-метрики из пайплайна](../../tools-and-setup/ci-cd/gitlab-ci/environments-and-deploy/index.md).

## Уровни производительности

Последняя таблица четырёх уровней, которую удалось сверить, — из отчёта 2024 года (значения по обзору
отчёта; сам PDF в этой сессии открыть не удалось):

| Уровень | Change lead time | Deployment frequency | Change fail rate | Recovery time |
|---------|------------------|----------------------|------------------|---------------|
| Elite | меньше дня | по требованию | 5% | меньше часа |
| High | от дня до недели | от раза в день до раза в неделю | 20% | меньше дня |
| Medium | от недели до месяца | от раза в неделю до раза в месяц | 10% | меньше дня |
| Low | от 1 до 6 месяцев | от раза в месяц до раза в полгода | 40% | от недели до месяца |

У medium change fail rate ниже, чем у high: уровни — результат кластерного анализа ответов за конкретный год,
а не шкала с монотонными порогами. Поэтому «мы high по трём метрикам из четырёх» — некорректное прочтение.

В отчёте 2025 года по опросу почти 5000 специалистов описаны семь профилей команд, построенных по восьми
факторам (throughput, instability, результативность команды и продукта, личная эффективность, доля ценной
работы, friction, burnout). Доли по обзорам отчёта: Foundational challenges 10%, Legacy bottleneck 11%,
Constrained by process 17%, High impact, low cadence 7%, Stable and methodical 15%, Pragmatic performers 20%,
Harmonious high-achievers 20%. Профиль читается как диагноз: «Constrained by process» — стабильная система при
высоких friction и выгорании, то есть чинить надо процесс, а не пайплайн.

## Ловушки

Список с dora.dev, с симптомами:

- Метрика как цель. Общая для всех цель вида «каждая команда деплоит несколько раз в день» подталкивает
  подгонять числа: например, дробить релизы или не регистрировать сбои.
- Одна метрика вместо набора. Throughput и instability намеренно стоят в паре: рост частоты при растущем
  change fail rate — не улучшение.
- Сравнение разных систем и соревнование команд. Мобильное приложение с ревью в сторе и внутренний API живут
  в разных ограничениях; сравнивать имеет смысл команду с собой во времени.
- Раздельное владение: скорость «принадлежит» разработке, стабильность — эксплуатации. Метрики считаются на
  сервис или приложение и принадлежат всем, кто его поставляет.
- Измерение ради измерения: сложная интеграция данных может не окупить затраты. Руководство DORA по value
  stream management отдельно оговаривает, что данным достаточно низкой точности.
- Отраслевая специфика как оправдание («у нас регулятор»).

К этому же относится подмена определений: «MTTR по тикетам поддержки» или «change fail rate по багам из
трекера» под именем DORA-метрик.

## Связь с SLO и картой потока

- DORA описывает поставку, [SLO](../sre-practices/slo/index.md) — то, что видит пользователь. Сбой после
  развёртывания тратит error budget; исчерпанный бюджет по политике останавливает релизы и роняет deployment
  frequency. Эти два набора чисел смотрят вместе.
- Руководство DORA по value stream management делит поток на happy path (обычная поставка, измеряется lead
  time и deployment frequency) и recovery path (срочные исправления, измеряется change fail rate и recovery
  time). Объём работы на recovery path = change fail rate × deployment frequency.
- Change lead time показывает, что поставка медленная, но не где. Узкое место ищут
  [картой потока](../../engineering-practices/value-stream-mapping/index.md).
- Согласования и окна изменений, которые удлиняют lead time, —
  [Change Management](../change-management/index.md).

## Источники

- [DORA, Software delivery performance metrics](https://dora.dev/guides/dora-metrics/)
- [DORA, A history of DORA's software delivery metrics](https://dora.dev/guides/dora-metrics/history/)
- [DORA, Value stream management](https://dora.dev/guides/value-stream-management/)
- [DORA Research, список отчётов](https://dora.dev/research/)
- [GitLab Docs, DORA metrics](https://docs.gitlab.com/user/analytics/dora_metrics/)
- [GitLab Docs, DORA4 metrics API](https://docs.gitlab.com/api/dora/metrics/)
- [Octopus Deploy, обзор кластеров отчёта DORA 2024](https://octopus.com/blog/2024-devops-performance-clusters)
- [RDEL #113, семь профилей команд отчёта DORA 2025](https://rdel.substack.com/p/rdel-113-what-are-the-seven-team)
