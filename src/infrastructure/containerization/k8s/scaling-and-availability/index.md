# Scaling и availability: HPA, PDB, topology spread

Три независимых механизма: HPA меняет число реплик под нагрузку, PodDisruptionBudget ограничивает, сколько
подов можно забрать при обслуживании узлов, topology spread не даёт всем репликам оказаться на одном узле.
Каждый настраивается отдельно, а ломаются они чаще всего на стыке друг с другом и с rollout. Дефолты сверены
с документацией Kubernetes 1.37.

## HorizontalPodAutoscaler

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: api
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: api
  minReplicas: 3
  maxReplicas: 12
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 60
  behavior:
    scaleUp:
      stabilizationWindowSeconds: 0
      policies:
        - type: Percent
          value: 100
          periodSeconds: 30
    scaleDown:
      stabilizationWindowSeconds: 300
      policies:
        - type: Pods
          value: 1
          periodSeconds: 60
```

Контроллер раз в 15 секунд считает:

```text
desiredReplicas = ceil(currentReplicas × currentMetricValue / desiredMetricValue)
```

Пример: 4 реплики, средняя утилизация CPU 90% при цели 60% → `ceil(4 × 90 / 60) = 6`. Если отношение
отличается от 1 меньше чем на 10% (tolerance по умолчанию 0,1), масштабирования нет: при цели 60% коридор
бездействия — от 54% до 66%. С 1.37 tolerance можно задать на объекте, отдельно для `scaleUp` и `scaleDown`
(поле `tolerance` в `behavior`, stable); раньше это был только общий флаг kube-controller-manager.

Что нужно знать о расчёте:

- `Utilization` — это процент от `requests`, а не от limit и не от ядра. Под с `requests.cpu: 250m`,
  потребляющий 200m, загружен на 80%. Без request метрика не определена, и HPA по ней ничего не делает.
  Заниженный request даёт постоянную «перегрузку» и раздутое число реплик.
- Для ресурсных метрик нужен metrics-server, для метрик приложения и внешних — адаптер, реализующий
  `custom.metrics.k8s.io` или `external.metrics.k8s.io` (prometheus-adapter, KEDA).
- При нескольких метриках берётся максимум из рассчитанных значений.
- Поды, которые ещё не Ready, при расчёте по CPU откладываются, а при возможном scale up считаются
  потребляющими 0% — это гасит скачок от прогрева. Окна задаются флагами контроллера:
  `--horizontal-pod-autoscaler-initial-readiness-delay` (30 секунд) и
  `--horizontal-pod-autoscaler-cpu-initialization-period` (5 минут).
- Тип метрики `ContainerResource` (stable с 1.30) считает утилизацию одного контейнера — нужен, когда в поде
  есть sidecar, размывающий среднее.

`behavior` по умолчанию: вверх — без окна стабилизации, за 15 секунд не больше чем удвоение или +4 пода
(берётся большее); вниз — окно 300 секунд (используется максимум из рекомендаций за окно) и до 100% реплик
за 15 секунд. Манифест выше смягчает спуск до одного пода в минуту: резкий scale down после пика — частая
причина второй волны перегрузки. `selectPolicy: Disabled` запрещает масштабирование в данном направлении.

Чем масштабировать:

- CPU подходит для CPU-bound HTTP-сервисов. Для сервиса, который в основном ждёт БД или внешний API, CPU
  остаётся низким при исчерпанных воркерах — нужна метрика приложения: запросы в секунду на под, занятые
  воркеры PHP-FPM.
- Память — плохой сигнал: многие рантаймы неохотно возвращают её ОС, и scale down может не наступить.
- Воркеры очереди масштабируют по внешней метрике — длине очереди или лагу. `minReplicas: 0` для таких
  случаев на 1.37 — beta и включён по умолчанию (gate `HPAScaleToZero`), работает только при наличии
  object- или external-метрики.
- HPA не поможет, если узким местом является общая БД: больше реплик — больше соединений к ней.

Диагностика:

```bash
kubectl get hpa api
kubectl describe hpa api
kubectl top pod --selector=app.kubernetes.io/name=api
```

В `describe` смотреть на `Conditions`: `ScalingActive=False` — метрика не получена (нет metrics-server, нет
requests), `ScalingLimited=True` — упёрлись в `minReplicas`/`maxReplicas`. `<unknown>/60%` в колонке TARGETS —
то же отсутствие метрики.

## PodDisruptionBudget

```yaml
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: api
spec:
  maxUnavailable: 1
  unhealthyPodEvictionPolicy: AlwaysAllow
  selector:
    matchLabels:
      app.kubernetes.io/name: api
```

PDB действует только на добровольные прерывания, идущие через Eviction API: `kubectl drain`, обновление
узлов, cluster autoscaler. Он не защищает от падения узла, от вытеснения kubelet при нехватке ресурсов и от
`kubectl delete pod`.

- Задаётся одно из двух: `minAvailable` или `maxUnavailable`, числом или процентом (проценты округляются
  вверх). Документация рекомендует `maxUnavailable`: он сам следует за числом реплик, что важно при HPA.
- Бюджет, не допускающий ни одного прерывания, блокирует drain навсегда. Классика — `minAvailable: 1` при
  одной реплике или `maxUnavailable: 0`. Симптом — обновление узлов зависло, в выводе `kubectl drain`
  повторяется `Cannot evict pod as it would violate the pod's disruption budget`.
- `unhealthyPodEvictionPolicy` по умолчанию `IfHealthyBudget`: под, который Running, но не Ready, нельзя
  вытеснить, пока приложение не набрало нужное число здоровых подов. Приложение в `CrashLoopBackOff` при этом
  блокирует drain. `AlwaysAllow` (stable с 1.31) разрешает вытеснять нездоровые поды всегда.
- Rolling update самого Deployment бюджетом не ограничен — там действуют `maxSurge`/`maxUnavailable`. Но
  поды, недоступные из-за выката, учитываются в бюджете: drain во время rollout может ждать его окончания.

```bash
kubectl get pdb
kubectl get pdb api -o jsonpath='{.status.currentHealthy}/{.status.desiredHealthy} allowed={.status.disruptionsAllowed}'
```

`ALLOWED DISRUPTIONS: 0` в спокойном состоянии — признак бюджета, который заблокирует обслуживание.

## Распределение по узлам и зонам

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api
spec:
  selector:
    matchLabels:
      app.kubernetes.io/name: api
  template:
    metadata:
      labels:
        app.kubernetes.io/name: api
    spec:
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: topology.kubernetes.io/zone
          whenUnsatisfiable: ScheduleAnyway
          labelSelector:
            matchLabels:
              app.kubernetes.io/name: api
          matchLabelKeys:
            - pod-template-hash
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: DoNotSchedule
          labelSelector:
            matchLabels:
              app.kubernetes.io/name: api
          matchLabelKeys:
            - pod-template-hash
      containers:
        - name: app
          image: registry.example.com/shop/api:1.4.2
```

- `maxSkew` — допустимая разница в числе подов между доменами (`topologyKey` — метка узла).
- `whenUnsatisfiable: DoNotSchedule` (дефолт) оставит под в Pending, если условие нельзя выполнить;
  `ScheduleAnyway` превращает ограничение в предпочтение.
- Если своих ограничений нет, планировщик применяет встроенные: `maxSkew: 3` по узлам и `maxSkew: 5` по зонам,
  оба `ScheduleAnyway`. Это мягкое пожелание: три реплики на одном узле ему не противоречат.
- `matchLabelKeys: [pod-template-hash]` (beta, включено по умолчанию с 1.27) считает перекос отдельно для
  каждой ревизии Deployment. Без него во время выката старые и новые поды считаются вместе, и новая ревизия
  может встать неравномерно: после удаления старых подов перекос остаётся.
- Ограничения проверяются только при планировании. После scale down или падения узла распределение может
  стать неравномерным, и само оно не восстановится — для этого существует Descheduler.

`podAntiAffinity` в режиме `requiredDuringSchedulingIgnoredDuringExecution` по `kubernetes.io/hostname` — более
жёсткий вариант: не больше одного пода на узел. Он же ограничивает число реплик числом узлов.

## Как это сочетается с rollout

- **HPA и `replicas` в манифесте.** Каждый `kubectl apply` с полем `spec.replicas` сбрасывает число реплик к
  значению из манифеста — в пике это внезапный scale down. Когда Deployment управляется HPA, поле убирают.
  При первом удалении поля из уже применённого манифеста число реплик на время падает до дефолта 1;
  документация описывает, как этого избежать (`kubectl apply edit-last-applied` или передача владения полем
  при server-side apply).
- **Жёсткое распределение и `maxSurge`.** Если узлов столько же, сколько реплик, а anti-affinity или
  `DoNotSchedule` требуют по одному поду на узел, surge-поду некуда встать: rollout с `maxUnavailable: 0`
  зависнет с подом в Pending. Варианты — `maxSurge: 0, maxUnavailable: 1` или мягкое ограничение.
- **PDB и `minReplicas`.** PDB имеет смысл при двух и более репликах. `minReplicas` в HPA должен оставлять
  запас: при `minReplicas: 2` и `maxUnavailable: 1` на время drain остаётся один под — выдержит ли он нагрузку?
- **Rollout и метрики HPA.** Новые поды до готовности в расчёт CPU не входят, но холодный старт (opcache,
  JIT, пулы соединений) сразу после Ready даёт всплеск CPU и лишний scale up. Его сглаживают `startupProbe`
  с прогревом и `minReadySeconds`.
- **Ёмкость.** Выкат с `maxSurge`, пик HPA и drain узла могут совпасть. `maxReplicas`, ResourceQuota и запас
  на узлах стоит считать на этот случай, а не на средний день.

## См. также

- [Workloads](../workloads/index.md) — `maxSurge`/`maxUnavailable` и остальные параметры Deployment.
- [Resources](../resources/index.md) — requests, от которых считается утилизация.
- [Pod lifecycle](../pod-lifecycle/index.md) — что происходит с подом при eviction и scale down.
- [Load shedding](../../../resilience/load-shedding/index.md) — что делать, когда масштабирование не успевает.

## Источники

- [Horizontal Pod Autoscaling](https://kubernetes.io/docs/concepts/workloads/autoscaling/horizontal-pod-autoscale/)
- [Specifying a Disruption Budget for your Application](https://kubernetes.io/docs/tasks/run-application/configure-pdb/)
- [Disruptions](https://kubernetes.io/docs/concepts/workloads/pods/disruptions/)
- [Pod Topology Spread Constraints](https://kubernetes.io/docs/concepts/scheduling-eviction/topology-spread-constraints/)
- [Feature Gates](https://kubernetes.io/docs/reference/command-line-tools-reference/feature-gates/)
