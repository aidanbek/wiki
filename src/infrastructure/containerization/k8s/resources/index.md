# Resources: requests, limits, QoS

`requests` и `limits` — это два разных механизма с разными последствиями ошибки. Request определяет, куда под
встанет и что ему гарантировано; limit — что с ним сделают, когда он возьмёт больше. Дефолты и статусы сверены
с документацией Kubernetes 1.37.

## Что делает каждое поле

| | `requests` | `limits` |
|---|---|---|
| Кто использует | планировщик: сумма requests на узле не превышает его ёмкость | kubelet и ядро через cgroups |
| CPU | доля процессорного времени при конкуренции | жёсткий потолок: throttling |
| Память | гарантированный минимум, основа для eviction | превышение — OOM kill контейнера |
| Если не задано | под `BestEffort`, планировщик считает его нулевым | контейнер может занять весь узел |

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: resources-demo
spec:
  containers:
    - name: app
      image: registry.example.com/shop/api:1.4.2
      resources:
        requests:
          cpu: 250m
          memory: 256Mi
        limits:
          memory: 256Mi
```

- Планировщик смотрит только на requests, а не на фактическое потребление: под не встанет на полупустой узел,
  если сумма requests на нём уже выбрана.
- Задан только limit — Kubernetes копирует его в request. Задан только request — limit отсутствует (если его
  не подставит LimitRange).
- CPU: `1` — одно ядро, `250m` — четверть, точность не выше `1m`. Память: `Mi`/`Gi` — степени двойки, `M`/`G` —
  десятичные. Суффикс чувствителен к регистру: `memory: 400m` — это 0,4 байта, а не 400 мегабайт.
- Эффективный request пода — сумма по контейнерам (с поправкой на init-контейнеры, см.
  [pod-lifecycle](../pod-lifecycle/index.md)). Лимиты на уровне пода (`spec.resources`) на 1.37 — beta
  (с 1.34).

## QoS-классы

Класс вычисляется при создании пода и не меняется; виден в `status.qosClass`.

| Класс | Условие | Что это даёт |
|---|---|---|
| `Guaranteed` | у каждого контейнера заданы CPU и память, и request равен limit | вытесняется последним, `oom_score_adj` −997 |
| `Burstable` | задан хотя бы один request или limit, но условие Guaranteed не выполнено | `oom_score_adj` от 2 до 999, тем выше, чем меньше request памяти |
| `BestEffort` | не задано ничего | вытесняется первым, `oom_score_adj` 1000 |

Манифест выше — `Burstable`: нет CPU limit. Чтобы получить `Guaranteed`, нужен `limits.cpu`, равный request.

## CPU: throttling

CPU limit реализован через CFS quota: контейнеру выдаётся `limit × период` процессорного времени на каждый
период, по умолчанию 100 мс (`cpuCFSQuotaPeriod` в конфигурации kubelet). Исчерпал квоту — все потоки
контейнера стоят до конца периода.

Пример: `limits.cpu: 500m` даёт 50 мс CPU на каждые 100 мс. Процесс с четырьмя активными потоками сожжёт
квоту за 12,5 мс реального времени и будет стоять оставшиеся 87,5 мс. Средняя загрузка на графике при этом
может быть 30–40% от лимита, а p99 времени ответа — расти на десятки миллисекунд. Поэтому throttling ищут
не по `kubectl top`, а по счётчикам cAdvisor:

```promql
sum by (namespace, pod, container) (rate(container_cpu_cfs_throttled_periods_total[5m]))
/
sum by (namespace, pod, container) (rate(container_cpu_cfs_periods_total[5m]))
```

Результат — доля периодов, в которых контейнер был ограничен. Изнутри контейнера на cgroup v2 то же видно в
`/sys/fs/cgroup/cpu.stat` (`nr_periods`, `nr_throttled`, `throttled_usec`), а сам лимит — в
`/sys/fs/cgroup/cpu.max`.

Ставить ли CPU limit — компромисс:

- Без limit контейнер использует свободные ядра узла, а при конкуренции получает долю пропорционально request.
  Throttling нет, но поведение зависит от соседей, и класс `Guaranteed` недоступен.
- С limit поведение предсказуемо и одинаково на любом узле, но всплеск (прогрев, GC, пик запросов) упирается
  в квоту, даже когда узел простаивает.
- Request ставят всегда: без него планировщик считает под бесплатным, а при нехватке CPU он получит минимум.

Рантайм должен знать о лимите, иначе создаст потоков по числу ядер узла. Go с версии 1.25 сам выставляет
`GOMAXPROCS` по CPU limit cgroup (request не учитывается); на более старых версиях ставят переменную
`GOMAXPROCS` или `uber-go/automaxprocs`. У PHP-FPM аналог — число воркеров `pm.max_children`.

## Память: OOMKilled и eviction

Память не сжимаема, поэтому сценариев два, и выглядят они по-разному.

Превышен limit контейнера — ядро убивает процесс внутри cgroup контейнера. Под остаётся на узле, контейнер
перезапускается по `restartPolicy`:

```text
Last State:     Terminated
  Reason:       OOMKilled
  Exit Code:    137
Restart Count:  4
```

Памяти не хватает узлу — kubelet начинает eviction, когда доступной памяти меньше порога (дефолт на Linux —
`memory.available<100Mi`). Первыми вытесняются поды, потребляющие больше своего request, с учётом приоритета.
Вытесненный под получает фазу `Failed` и причину `Evicted`; при hard eviction kubelet не соблюдает ни
PodDisruptionBudget, ни `terminationGracePeriodSeconds`. Если kubelet не успел, срабатывает OOM killer ядра и
выбирает жертву по `oom_score_adj` из таблицы выше.

Отсюда практика: `requests.memory` равен `limits.memory`. Под с request 256Mi и limit 1Gi планировщик поставит
на узел, где есть 256Mi, а при росте потребления он станет первым кандидатом на вытеснение.

- `kubectl top` и метрика `container_memory_working_set_bytes` показывают working set — в него входит и
  активный page cache, так что интенсивная работа с файлами тоже видна как рост памяти контейнера.
- `emptyDir` с `medium: Memory` (tmpfs) считается в память контейнера.
- У PHP `memory_limit` действует на один запрос, а limit контейнера — на все воркеры сразу. Оценка сверху:
  `pm.max_children × память воркера + мастер и opcache ≤ limits.memory`. Если она не сходится, под будет
  получать OOMKilled под нагрузкой, а не в покое.
- Для Go при заданном limit ставят `GOMEMLIMIT` чуть ниже него, иначе GC не знает о потолке.

## Как подбирать значения

Подбор итеративный: стартовые значения, наблюдение под реальной нагрузкой, корректировка.

1. Снять фактическое потребление за период с типичным пиком (неделя): `container_cpu_usage_seconds_total` и
   `container_memory_working_set_bytes`.
2. `requests.cpu` — около высокого перцентиля потребления (p90–p95), а не среднего: по request считается и
   планирование, и утилизация для HPA (см. [scaling-and-availability](../scaling-and-availability/index.md)).
3. `requests.memory = limits.memory` — наблюдаемый максимум плюс запас; запас 20–30% — разумная отправная
   точка, дальше смотреть на рестарты с OOMKilled.
4. `limits.cpu` — либо не ставить, либо в разы выше request и проверять долю throttled-периодов.
5. Повторять после заметных изменений кода или профиля нагрузки. Vertical Pod Autoscaler в режиме рекомендаций
   делает шаги 1–3 автоматически и показывает предлагаемые значения, не применяя их.

Изменить ресурсы работающего пода без пересоздания можно через in-place resize (stable с 1.35, нужен kubectl
не старее 1.32). QoS-класс при этом менять нельзя, а уменьшение лимита памяти ниже текущего потребления не
применится:

```bash
kubectl patch pod api-7d9c5b6f4-x2k8p --subresource resize --patch \
  '{"spec":{"containers":[{"name":"app","resources":{"requests":{"cpu":"500m"}}}]}}'
```

Это правка конкретного пода: шаблон Deployment не меняется, следующий выкат вернёт старые значения.

## LimitRange и ResourceQuota

Оба объекта действуют на namespace и срабатывают при admission, уже работающие поды не затрагивают.

```yaml
apiVersion: v1
kind: LimitRange
metadata:
  name: container-defaults
spec:
  limits:
    - type: Container
      defaultRequest:
        cpu: 100m
        memory: 128Mi
      default:
        memory: 256Mi
      max:
        memory: 2Gi
---
apiVersion: v1
kind: ResourceQuota
metadata:
  name: team-quota
spec:
  hard:
    requests.cpu: "8"
    requests.memory: 16Gi
    limits.memory: 16Gi
    pods: "40"
```

- LimitRange подставляет `defaultRequest`/`default` контейнерам без значений и отклоняет выходящие за
  `min`/`max`. Согласованность дефолтов он не проверяет: если `default` (limit) меньше request, заданного в
  поде явно, под будет отклонён с ошибкой `must be less than or equal to cpu limit` (или `memory limit`).
- ResourceQuota ограничивает сумму по namespace. Если квота задана на `cpu` или `memory`, каждый новый под
  обязан указать соответствующий request или limit, иначе запрос отклоняется с `403 Forbidden` — поэтому
  квоту обычно ставят в паре с LimitRange.
- Квота участвует в выкате: с `maxSurge: 1` на время rollout нужен запас под лишний под. Симптом нехватки —
  ReplicaSet с событием `FailedCreate … exceeded quota`, а новых подов нет вообще, даже в Pending.

## Диагностика

```bash
kubectl top pod --containers --sort-by=memory
kubectl top node
kubectl get pod api-7d9c5b6f4-x2k8p -o jsonpath='{.status.qosClass}'
kubectl describe pod api-7d9c5b6f4-x2k8p
kubectl describe node worker-1
kubectl describe quota --namespace=shop
kubectl describe limitrange --namespace=shop
kubectl get events --field-selector reason=FailedScheduling
kubectl exec api-7d9c5b6f4-x2k8p -- cat /sys/fs/cgroup/cpu.stat /sys/fs/cgroup/memory.events
```

`kubectl top` требует metrics-server и показывает текущее потребление с задержкой, без истории. В
`describe node` раздел `Allocated resources` — сумма requests и limits по узлу: по нему видно, почему
планировщик не находит место при низкой фактической загрузке. Событие `FailedScheduling` с текстом
`0/N nodes are available: Insufficient cpu` — запрошено больше, чем свободно по requests. Файл `memory.events`
(cgroup v2) содержит счётчики `oom` и `oom_kill` для cgroup контейнера.

## См. также

- [Debugging](../debugging/index.md) — что делать с OOMKilled, Evicted и Pending.
- [Docker](../../docker/index.md) — те же cgroups на одном хосте.
- [PromQL](../../../observability/metrics/promql/index.md) — язык запросов для метрик throttling и памяти.
- [Go: scheduler and memory](../../../../languages/go/scheduler-and-memory/index.md) — `GOMAXPROCS`, GC и
  `GOMEMLIMIT` со стороны рантайма.
- [PHP runtime](../../../../languages/php/runtime/index.md) — PHP-FPM и его пул процессов.

## Источники

- [Resource Management for Pods and Containers](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/)
- [Pod Quality of Service Classes](https://kubernetes.io/docs/concepts/workloads/pods/pod-qos/)
- [Node-pressure Eviction](https://kubernetes.io/docs/concepts/scheduling-eviction/node-pressure-eviction/)
- [Resize CPU and Memory Resources assigned to Containers](https://kubernetes.io/docs/tasks/configure-pod-container/resize-container-resources/)
- [Limit Ranges](https://kubernetes.io/docs/concepts/policy/limit-range/)
- [Resource Quotas](https://kubernetes.io/docs/concepts/policy/resource-quotas/)
- [cAdvisor: Prometheus metrics](https://github.com/google/cadvisor/blob/master/docs/storage/prometheus.md)
- [Go 1.25 Release Notes: container-aware GOMAXPROCS](https://go.dev/doc/go1.25)
