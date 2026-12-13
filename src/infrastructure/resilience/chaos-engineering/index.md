# Chaos Engineering

Chaos engineering — эксперименты, в которых сбой вносят намеренно и под контролем, чтобы проверить, что
[таймауты](../timeout-strategies/index.md), [повторы](../retry-patterns/index.md),
[circuit breaker](../circuit-breaker/index.md) и [fallback](../fallback-patterns/index.md) работают так, как
описаны, — до того, как тот же сбой случится сам в худший момент. Здесь — формат эксперимента, Chaos Mesh и Litmus
для Kubernetes, Toxiproxy для локальных тестов, game days и с чего начать небольшой команде.

Сверено с principlesofchaos.org, документацией Chaos Mesh 2.8.9, LitmusChaos 3.33.0 и README Toxiproxy v2.13.0
(декабрь 2026). Код на странице не запускался.

## Формат эксперимента

Principles of Chaos Engineering описывают эксперимент в четыре шага:

1. Определить устойчивое состояние (steady state) как измеримый выход системы.
2. Выдвинуть гипотезу, что оно сохранится и в контрольной, и в экспериментальной группе.
3. Внести переменные, отражающие реальные события: падение сервера, отказ диска, разрыв сети.
4. Пытаться опровергнуть гипотезу, ища разницу в устойчивом состоянии между группами.

Устойчивое состояние — это метрики, которые видит пользователь или бизнес (пропускная способность, доля ошибок,
задержка), а не внутренние показатели вроде загрузки CPU. Если система деградировала, а SLI не изменился, —
гипотеза подтвердилась; если CPU в норме, а заказы не оформляются, — нет.

Карточка эксперимента заполняется до запуска:

```text
Название:          задержка oms 1 с для main-backend
Устойчивое:        успешные ответы /api/product/* ≥ 99,5 %, p99 < 1,2 с, оформление заказов на уровне прошлой недели
Гипотеза:          breaker на oms размыкается за ≤ 10 с, карточка товара отдаёт цены из кэша с признаком stale,
                   оформление заказа отвечает понятной ошибкой, воркеры PHP-FPM не исчерпываются
Сбой:              NetworkChaos delay 1000ms на поды oms, направление от main-backend, 10 минут
Радиус поражения:  staging; в проде — один под main-backend из шести, рабочее время
Условия остановки: успешные ответы < 98 % 2 минуты подряд; занятые воркеры FPM > 90 %; любой алерт уровня critical;
                   решение любого участника
Откат:             kubectl delete networkchaos oms-delay -n shop
Наблюдение:        дашборд main-backend, метрики breaker'а, ошибки в Sentry
Результат:         подтверждена / опровергнута; найденное — задачи с владельцами
```

**Радиус поражения** (blast radius) ограничивают по осям: окружение (staging → прод), доля целей (один под →
процент подов), доля трафика (канареечный под, отдельный пользователь), длительность, время суток. Расширяют по
одной оси за раз и только после подтверждённой гипотезы на меньшем радиусе.

**Условия остановки** (abort conditions) — пороги на тех же метриках steady state, при которых эксперимент
прекращают немедленно. Их проверяет автоматика (probe в Litmus, проверки статуса в Chaos Mesh) или человек,
которому поручено только это. Эксперимент, который невозможно остановить быстрее, чем начнётся инцидент, не
запускают.

Опровергнутая гипотеза — успех эксперимента: найдено слабое место, которое не стало инцидентом.

## Какие сбои вносить

| Сбой | Что проверяет | Чем внести |
|---|---|---|
| убийство пода | readiness, graceful shutdown, повтор на прокси | `kubectl delete pod`, PodChaos `pod-kill` |
| под не отвечает, но жив | liveness probe, таймауты вызывающих | PodChaos `pod-failure`, `kill -STOP` |
| задержка сети к зависимости | таймауты, breaker, fallback, исчерпание пулов | NetworkChaos `delay`, Toxiproxy `latency` |
| разрыв сети, потеря пакетов | connect-таймауты, повторы | NetworkChaos `partition`, `loss` |
| зависимость отвечает 5xx | breaker, retry, fallback | HTTPChaos, заглушка, Toxiproxy `reset_peer` |
| Redis, RabbitMQ или узел PostgreSQL недоступен | отказ кэша и сессий, переподключение, failover | масштабирование в 0, PodChaos, Toxiproxy `down` |
| отказ DNS | кэш DNS, таймауты резолва | DNSChaos |
| нехватка CPU или памяти | лимиты, OOMKilled, деградация под нагрузкой | StressChaos |
| сдвиг часов | TTL, подписи, токены с истечением | TimeChaos |
| отказ зоны или узла | распределение подов, PDB | drain узла |

## Chaos Mesh

Chaos Mesh — проект CNCF для Kubernetes; эксперименты задаются CRD с `apiVersion: chaos-mesh.org/v1alpha1`.
Основные виды: `PodChaos`, `NetworkChaos`, `StressChaos`, `IOChaos`, `HTTPChaos`, `TimeChaos`, `DNSChaos`. Сверху —
`Schedule` для запуска по расписанию и `Workflow` для цепочек экспериментов с проверками статуса (`StatusCheck`).

Установка Helm-чартом:

```shell
helm repo add chaos-mesh https://charts.chaos-mesh.org
helm install chaos-mesh chaos-mesh/chaos-mesh -n=chaos-mesh --create-namespace --version 2.8.9 \
  --set chaosDaemon.runtime=containerd \
  --set chaosDaemon.socketPath=/run/containerd/containerd.sock
```

- По умолчанию `clusterScoped: true` — эксперименты могут затронуть любой namespace. `clusterScoped: false` с
  `controllerManager.targetNamespace` ограничивает Chaos Mesh одним namespace, но установке всё равно нужны права на
  CRD и ClusterRole.
- Dashboard по умолчанию работает в safe mode без аутентификации — только для непродовых установок.

Задержка сети к `oms` для одного пода:

```yaml
apiVersion: chaos-mesh.org/v1alpha1
kind: NetworkChaos
metadata:
  name: oms-delay
  namespace: shop
spec:
  action: delay
  mode: one
  selector:
    namespaces:
      - shop
    labelSelectors:
      app: oms
  delay:
    latency: 1000ms
    jitter: 100ms
    correlation: '50'
  direction: to
  duration: 10m
```

Отказ одного пода из группы на 30 секунд:

```yaml
apiVersion: chaos-mesh.org/v1alpha1
kind: PodChaos
metadata:
  name: backend-pod-failure
  namespace: shop
spec:
  action: pod-failure
  mode: one
  duration: 30s
  selector:
    labelSelectors:
      app: main-backend
```

- `action` у `NetworkChaos`: `netem`, `delay`, `loss`, `duplicate`, `corrupt`, `partition`, `bandwidth`; у
  `PodChaos`: `pod-kill`, `pod-failure`, `container-kill`.
- `mode` выбирает цели среди подходящих под `selector`: `one`, `all`, `fixed` (число), `fixed-percent`,
  `random-max-percent`. Это и есть радиус поражения в манифесте.
- `direction` у `NetworkChaos` — `to` (по умолчанию), `from` или `both`; `target` задаёт вторую сторону, если
  задерживать надо только трафик между двумя группами подов.
- Остановить эксперимент — удалить объект: `kubectl delete networkchaos oms-delay -n shop`.

## LitmusChaos

LitmusChaos — инкубационный проект CNCF. Состоит из ChaosCenter (веб-интерфейс, хранение сценариев) и операторов в
кластере. Ключевые CRD: `ChaosExperiment` (описание сбоя из ChaosHub), `ChaosEngine` (запуск сбоя на конкретное
приложение), `ChaosResult` (вердикт).

Сильная сторона Litmus — **probes**: проверки steady state, встроенные в эксперимент. Они описываются в
`ChaosEngine` в `.spec.experiments[].spec.probe`.

| Тип | Что проверяет |
|---|---|
| `httpProbe` | код ответа или тело по URL |
| `cmdProbe` | вывод команды |
| `k8sProbe` | наличие или состояние ресурсов Kubernetes |
| `promProbe` | результат запроса PromQL |

| Режим | Когда выполняется |
|---|---|
| `SOT` | до внесения сбоя |
| `EOT` | после сбоя |
| `Edge` | до и после |
| `Continuous` | всё время эксперимента с интервалом |
| `OnChaos` | только пока сбой действует |

`runProperties.stopOnFailure: true` останавливает сбой при провале пробы — так в манифест попадают условия
остановки.

```yaml
apiVersion: litmuschaos.io/v1alpha1
kind: ChaosEngine
metadata:
  name: backend-pod-delete
  namespace: shop
spec:
  engineState: active
  appinfo:
    appns: shop
    applabel: app=main-backend
    appkind: deployment
  chaosServiceAccount: pod-delete-sa
  experiments:
    - name: pod-delete
      spec:
        components:
          env:
            - name: TOTAL_CHAOS_DURATION
              value: '60'
            - name: CHAOS_INTERVAL
              value: '15'
            - name: FORCE
              value: 'false'
        probe:
          - name: success-ratio
            type: promProbe
            promProbe/inputs:
              endpoint: http://prometheus.monitoring:9090
              query: >-
                sum(rate(http_requests_total{service="main-backend",code!~"5.."}[1m]))
                / sum(rate(http_requests_total{service="main-backend"}[1m]))
              comparator:
                criteria: '>='
                value: '0.98'
            mode: Continuous
            runProperties:
              probeTimeout: 5s
              interval: 10s
              retry: 1
              probePollingInterval: 10s
              stopOnFailure: true
```

Что выбрать: Chaos Mesh проще поставить и описывать сбои прямо в YAML; Litmus даёт встроенные пробы, хаб готовых
экспериментов и интерфейс для сценариев, но тяжелее в установке. Для одной команды с GitOps обычно хватает Chaos
Mesh плюс собственные проверки в Prometheus.

## Toxiproxy: сбои в локальных и интеграционных тестах

Toxiproxy от Shopify — TCP-прокси, который вносит сбои по команде через HTTP API (порт 8474). Приложение ходит в
зависимость через прокси, тест включает «токсины».

| Токсин | Атрибуты | Что моделирует |
|---|---|---|
| `latency` | `latency`, `jitter` (мс) | медленная сеть или зависимость |
| `bandwidth` | `rate` (КБ/с) | узкий канал |
| `slow_close` | `delay` (мс) | медленное закрытие соединения |
| `timeout` | `timeout` (мс); 0 — держать соединение и терять данные | зависание |
| `reset_peer` | `timeout` (мс) | сброс соединения (RST) |
| `slicer` | `average_size`, `size_variation`, `delay` | ответ по кусочкам |
| `limit_data` | `bytes` | обрыв после N байт |

У каждого токсина `stream` (`downstream` по умолчанию или `upstream`) и `toxicity` — вероятность применения к
соединению (1.0 по умолчанию). «Выключить зависимость» — не токсин, а `enabled: false` у прокси.

```yaml
services:
  toxiproxy:
    image: ghcr.io/shopify/toxiproxy:2.13.0
    ports:
      - "8474:8474"
      - "26379:26379"
      - "25432:25432"
```

```shell
toxiproxy-cli create -l 0.0.0.0:26379 -u redis:6379 redis
toxiproxy-cli create -l 0.0.0.0:25432 -u postgres:5432 postgres
toxiproxy-cli toxic add -t latency -a latency=1000 redis
toxiproxy-cli toxic remove -n latency_downstream redis
```

Приложение в тестовом окружении указывает `REDIS_PORT=26379` и `DB_PORT=25432`. Интеграционный тест проверяет
fallback — то, что иначе выполняется раз в квартал:

```php
public function test_product_page_survives_slow_redis(): void
{
    Http::post('http://toxiproxy:8474/proxies/redis/toxics', [
        'name' => 'slow',
        'type' => 'latency',
        'attributes' => ['latency' => 2000],
    ]);

    try {
        $this->getJson('/api/product/42')
            ->assertOk()
            ->assertJsonPath('meta.degraded', true);
    } finally {
        Http::delete('http://toxiproxy:8474/proxies/redis/toxics/slow');
    }
}
```

## Game days

Game day — запланированная сессия, где команда вносит сбой и отрабатывает реакцию. В отличие от автоматического
эксперимента, проверяет людей и процесс: сработал ли алерт, кому он пришёл, нашёлся ли runbook, понятно ли по
дашбордам, что происходит.

Как провести:

- **Подготовка.** Сценарий и карточка эксперимента, участники, окружение, время; оповещение соседних команд и
  дежурного. Ведущий знает сценарий, дежурные — нет (или знают только время).
- **Роли.** Ведущий вносит сбой и следит за условиями остановки; реагирующие действуют как при реальном инциденте;
  наблюдатель записывает хронологию: когда сработал алерт, когда нашли причину, что мешало.
- **Ход.** Таймбокс 1–2 часа. Ведущий останавливает сбой по условиям остановки или по истечении времени, даже если
  команда не нашла причину.
- **Разбор.** Сразу после, в формате
  [post-mortem](../../../operational-excellence/incident-management/post-mortems/index.md) без поиска виноватых.
  Итог — задачи: алерт, runbook, таймаут, fallback.

Сценарии для первого game day: под `main-backend` убит под нагрузкой; Redis недоступен 5 минут; `oms` отвечает
с задержкой 3 с; RabbitMQ перезапускается; переключение PostgreSQL на реплику.

## С чего начать небольшой команде

Хаос-инженерия без наблюдаемости — просто авария. Порядок, при котором каждый шаг окупается сам:

1. **SLO и дашборды.** Без измеримого steady state гипотезу нечем проверить (см.
   [SLO](../../../operational-excellence/sre-practices/slo/index.md)).
2. **Toxiproxy в интеграционных тестах.** Каждый fallback и каждый breaker покрыт тестом с медленной или
   недоступной зависимостью. Дёшево, без риска.
3. **Ручные эксперименты на staging без инструментов.** `kubectl delete pod`, `kubectl scale --replicas=0` для
   зависимости, NetworkPolicy, запрещающая трафик к сервису. Карточка эксперимента заполняется так же.
4. **Первый game day на staging.** Проверить алерты, runbooks и дежурство.
5. **Chaos Mesh на staging по расписанию** (`Schedule`): регулярный `pod-kill` и задержка сети ловят регрессии в
   graceful shutdown и таймаутах после каждого релиза.
6. **Прод с минимальным радиусом.** Один под, рабочее время, вся команда на связи, не в день релиза и не при
   исчерпанном бюджете ошибок.

Первые находки почти всегда одинаковы: нет таймаута у какого-то клиента, health check проверяет зависимости и
снимает все поды разом, воркер очереди не переживает SIGTERM, алерт приходит не туда.

## Типичные ошибки

| Ошибка | Что происходит | Что делать |
|---|---|---|
| нет steady state в метриках | непонятно, прошёл ли эксперимент | сначала SLI и дашборд |
| нет условий остановки | эксперимент становится инцидентом | пороги, ответственный, команда отката заранее |
| сразу прод и большой радиус | реальный простой | staging, один под, расширение по одной оси |
| эксперимент без предупреждения | соседние команды чинят несуществующий инцидент | оповещение и пометка в канале инцидентов |
| находки не превращаются в задачи | тот же сбой повторяется | задача с владельцем на каждую находку |
| Chaos Mesh с правами на весь кластер и открытым dashboard | любой может уронить чужой namespace | `clusterScoped: false`, аутентификация |
| хаос вместо тестов | дорого ловить то, что ловит Toxiproxy в CI | сначала тесты, потом эксперименты |

## См. также

- [Circuit Breaker](../circuit-breaker/index.md), [Fallback Patterns](../fallback-patterns/index.md) — что
  проверяют эксперименты.
- [Timeout Strategies](../timeout-strategies/index.md) и [Retry Patterns](../retry-patterns/index.md) — что чаще
  всего оказывается не настроено.
- [Pod lifecycle](../../containerization/k8s/pod-lifecycle/index.md) — probes и graceful shutdown под `pod-kill`.
- [Testing in production](../../../testing/testing-in-production/index.md) — проверки на реальном трафике.
- [Load testing](../../../testing/load-testing/index.md) — нагрузка, на фоне которой вносят сбой.
- [Runbooks](../../../operational-excellence/incident-management/runbooks/index.md) — что проверяет game day.
- [SLO](../../../operational-excellence/sre-practices/slo/index.md) — steady state и бюджет ошибок.

## Источники

- [Principles of Chaos Engineering](https://principlesofchaos.org/)
- [Chaos Mesh 2.8.9: документация](https://chaos-mesh.org/docs/),
  [установка Helm](https://chaos-mesh.org/docs/production-installation-using-helm/),
  [NetworkChaos](https://chaos-mesh.org/docs/simulate-network-chaos-on-kubernetes/),
  [PodChaos](https://chaos-mesh.org/docs/simulate-pod-chaos-on-kubernetes/)
- [LitmusChaos 3.33.0: What is Litmus](https://docs.litmuschaos.io/docs/introduction/what-is-litmus),
  [Probes](https://docs.litmuschaos.io/docs/concepts/probes)
- [LitmusChaos: pod-delete](https://litmuschaos.github.io/litmus/experiments/categories/pods/pod-delete/)
- [Shopify/toxiproxy](https://github.com/Shopify/toxiproxy)
- [Google SRE Workbook](https://sre.google/workbook/table-of-contents/) — тестирование отказов и дежурство
