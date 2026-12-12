# Workloads: Deployment, StatefulSet, DaemonSet, Job, CronJob

Pod руками почти никогда не создают: его создаёт контроллер по шаблону `spec.template`. Выбор контроллера — это
ответ на вопрос «что должно произойти, когда под умрёт или изменится шаблон». Версии и дефолты ниже сверены с
документацией Kubernetes 1.37 (поддерживаемые ветки на декабрь 2026 — 1.35, 1.36, 1.37).

## Что для чего

| Объект | Гарантия | Типичное применение |
|---|---|---|
| Pod | никакой: умер узел — пода нет | отладка, разовый запуск `kubectl run` |
| Deployment | N взаимозаменяемых реплик, rolling update через ReplicaSet | HTTP API, воркеры очередей, всё stateless |
| StatefulSet | стабильное имя `name-0..N-1`, свой PVC на реплику, порядок запуска | БД, брокеры, всё с identity и диском |
| DaemonSet | по одному поду на каждый (подходящий) узел | сборщики логов, node-exporter, CNI |
| Job | довести до успешного завершения N подов | миграции, разовые пересчёты |
| CronJob | создаёт Job по расписанию | периодические задачи |

Практические границы:

- Воркер очереди — это Deployment, а не Job: процесс живёт постоянно, а единица работы — сообщение, не под.
- StatefulSet нужен ради identity и диска. Если приложению всё равно, как его зовут, и данных на диске нет,
  StatefulSet только замедлит выкаты (поды обновляются по одному, от старшего индекса к младшему) и потребует
  headless Service.
- StatefulSet не удаляет PVC при удалении и scale down по умолчанию; поведение задаёт
  `persistentVolumeClaimRetentionPolicy` (stable с 1.32).
- У DaemonSet дефолты rollout другие: `maxUnavailable: 1`, `maxSurge: 0`.

## Deployment веб-сервиса целиком

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api
  labels:
    app.kubernetes.io/name: api
spec:
  replicas: 4
  revisionHistoryLimit: 5
  progressDeadlineSeconds: 300
  minReadySeconds: 5
  selector:
    matchLabels:
      app.kubernetes.io/name: api
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxSurge: 1
      maxUnavailable: 0
  template:
    metadata:
      labels:
        app.kubernetes.io/name: api
    spec:
      terminationGracePeriodSeconds: 40
      containers:
        - name: app
          image: registry.example.com/shop/api:1.4.2
          ports:
            - name: http
              containerPort: 8080
          envFrom:
            - configMapRef:
                name: api-config
            - secretRef:
                name: api-secrets
          resources:
            requests:
              cpu: 250m
              memory: 256Mi
            limits:
              memory: 256Mi
          startupProbe:
            httpGet:
              path: /healthz
              port: http
            periodSeconds: 2
            failureThreshold: 30
          readinessProbe:
            httpGet:
              path: /ready
              port: http
            periodSeconds: 5
            failureThreshold: 2
          livenessProbe:
            httpGet:
              path: /healthz
              port: http
            periodSeconds: 10
            failureThreshold: 3
          lifecycle:
            preStop:
              sleep:
                seconds: 10
```

Что здесь не очевидно:

- `selector` неизменяем после создания, а метки шаблона обязаны ему соответствовать. Версию в селектор не кладут.
- Rollout запускает только изменение `spec.template`. Правка `replicas` — это масштабирование, а не выкат;
  изменение ConfigMap, на который ссылается под, выкат тоже не запускает
  (см. [configuration](../configuration/index.md)).
- Тег образа фиксированный. С `latest` шаблон не меняется, значит, и rollout не начнётся, а откат невозможен.
- `minReadySeconds: 5` — под считается available только после пяти секунд в Ready (дефолт 0). Это дешёвая
  защита от пода, который проходит первую проверку и падает сразу после неё.
- `preStop.sleep` — stable с 1.34; на более старых кластерах пишут `exec: ["sleep", "10"]`. Зачем пауза —
  в [pod-lifecycle](../pod-lifecycle/index.md).
- Если репликами управляет HPA, `replicas` из манифеста убирают
  (см. [scaling-and-availability](../scaling-and-availability/index.md)).

## Стратегия rollout

Дефолты Deployment: `strategy.type: RollingUpdate`, `maxSurge: 25%`, `maxUnavailable: 25%`,
`progressDeadlineSeconds: 600`, `revisionHistoryLimit: 10`, `minReadySeconds: 0`. Процент `maxSurge` округляется
вверх, `maxUnavailable` — вниз; оба нулями быть не могут.

| replicas | настройки | подов во время выката | минимум готовых |
|---|---|---|---|
| 4 | дефолт 25% / 25% | до 5 | 3 |
| 2 | дефолт 25% / 25% | до 3 | 2 (25% от 2 округляется до 0) |
| 4 | `maxSurge: 1`, `maxUnavailable: 0` | до 5 | 4 |
| 4 | `maxSurge: 0`, `maxUnavailable: 1` | 4 | 3 |
| 4 | `Recreate` | 0, затем 4 | 0 — простой |

- `maxUnavailable: 0` + `maxSurge: 1` — выкат без потери ёмкости, цена — место под один лишний под. Если в
  namespace упёрлись в ResourceQuota или на узлах нет места, новый под зависнет в Pending и rollout встанет.
- `maxSurge: 0` выбирают, когда лишний под поднять нельзя (квота, лицензия, один GPU).
- `Recreate` — когда две версии не могут работать одновременно (несовместимая схема, эксклюзивный RWO-том).
  Для обычного API это осознанный простой.
- По истечении `progressDeadlineSeconds` контроллер только выставляет условие `Progressing=False` с причиной
  `ProgressDeadlineExceeded`. Автоматического отката нет — его делает CI (`kubectl rollout status` вернёт
  ненулевой код), Helm с `--rollback-on-failure` или Argo Rollouts.

Команды выката:

```bash
kubectl rollout status deployment/api --timeout=5m
kubectl rollout history deployment/api
kubectl rollout undo deployment/api
kubectl rollout undo deployment/api --to-revision=3
kubectl rollout restart deployment/api
kubectl rollout pause deployment/api
kubectl rollout resume deployment/api
```

`rollout restart` добавляет в шаблон аннотацию `kubectl.kubernetes.io/restartedAt`, то есть это обычный rolling
update с теми же `maxSurge`/`maxUnavailable`. Во время выката одновременно работают две версии — требования к
совместимости API и схемы БД описаны в [rolling](../../../deployment/strategies/rolling/index.md) и
[zero-downtime](../../../deployment/strategies/zero-downtime/index.md).

## CronJob целиком

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: orders-export
spec:
  schedule: "15 3 * * *"
  timeZone: "Asia/Almaty"
  concurrencyPolicy: Forbid
  startingDeadlineSeconds: 600
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      backoffLimit: 2
      activeDeadlineSeconds: 3600
      ttlSecondsAfterFinished: 86400
      template:
        spec:
          restartPolicy: Never
          containers:
            - name: export
              image: registry.example.com/shop/api:1.4.2
              command: ["php", "artisan", "orders:export"]
              resources:
                requests:
                  cpu: 200m
                  memory: 256Mi
                limits:
                  memory: 512Mi
```

Параметры и ошибки вокруг них:

- `concurrencyPolicy` по умолчанию `Allow`: если запуск длится дольше интервала, запуски накладываются. `Forbid`
  пропускает новый запуск, пока идёт старый; `Replace` убивает старый и стартует новый. Для задач, которые
  пишут в БД, почти всегда нужен `Forbid`.
- `startingDeadlineSeconds` по умолчанию не задан — у запуска нет крайнего срока. Контроллер считает пропущенные
  срабатывания с последнего запуска; если их больше 100 (например, CronJob с `* * * * *` простоял `suspend` два
  часа), он пишет событие `TooManyMissedTimes` и запускает только последнее. Когда поле задано, пропуски
  считаются за это окно. Значение меньше 10 секунд не работает: контроллер проверяет расписание раз в 10 секунд.
- `timeZone` — stable с 1.27. Без него расписание считается в часовом поясе kube-controller-manager (обычно UTC).
  `CRON_TZ=`/`TZ=` внутри `schedule` API отклоняет с ошибкой валидации.
- `restartPolicy` у Job — только `Never` или `OnFailure`. С `OnFailure` контейнер перезапускается в том же поде,
  и при достижении `backoffLimit` под удаляется вместе с логами; с `Never` упавшие поды остаются, их логи
  можно прочитать.
- `backoffLimit` по умолчанию 6, задержка между попытками растёт 10s, 20s, 40s… до 10 минут.
  `activeDeadlineSeconds` ограничивает общее время Job и имеет приоритет над `backoffLimit`.
- `successfulJobsHistoryLimit` по умолчанию 3, `failedJobsHistoryLimit` — 1.
- Гарантии «ровно один раз» нет: документация прямо говорит, что в редких случаях Job может создаться дважды
  или не создаться вовсе. Задача должна быть идемпотентной
  (см. [idempotency](../../../async-processing/patterns/idempotency/index.md)).
- Правка CronJob не меняет уже запущенные Job.
- Имя CronJob — не длиннее 52 символов: контроллер дописывает к нему 11 символов, а предел имени Job — 63.

Ручной запуск вне расписания и проверка:

```bash
kubectl create job orders-export-manual --from=cronjob/orders-export
kubectl get jobs --selector=job-name=orders-export-manual
kubectl logs job/orders-export-manual
kubectl patch cronjob orders-export -p '{"spec":{"suspend":true}}'
```

## Job для миграций

Миграцию БД запускают отдельным Job до выката (Helm hook `pre-upgrade`, Argo CD sync wave или шаг CI), а не
init-контейнером в каждом поде: init-контейнер выполнится в каждой реплике и при каждом рестарте пода.
Для Job с разными типами сбоев полезен `podFailurePolicy` (stable с 1.31): он позволяет не тратить
`backoffLimit` на вытеснение пода с узла и сразу завершать Job при коде выхода, который повтором не лечится.

## См. также

- [Pod lifecycle](../pod-lifecycle/index.md) — probes и graceful shutdown из манифеста выше.
- [Resources](../resources/index.md) — как подобрать `requests`/`limits`.
- [Schedulers](../../../async-processing/schedulers/index.md) — планировщики задач вне Kubernetes.
- [Rollback](../../../deployment/rollback/index.md) — откат как часть процесса выкладки.

## Источники

- [Deployments](https://kubernetes.io/docs/concepts/workloads/controllers/deployment/)
- [CronJob](https://kubernetes.io/docs/concepts/workloads/controllers/cron-jobs/)
- [Jobs](https://kubernetes.io/docs/concepts/workloads/controllers/job/)
- [StatefulSets](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/)
- [Perform a Rolling Update on a DaemonSet](https://kubernetes.io/docs/tasks/manage-daemon/update-daemon-set/)
- [Kubernetes Releases](https://kubernetes.io/releases/)
- [Feature Gates](https://kubernetes.io/docs/reference/command-line-tools-reference/feature-gates/)
