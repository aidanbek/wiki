# Debugging: шпаргалка kubectl

Почти любая проблема с подом диагностируется тремя источниками в одном порядке: события (`describe`), логи
текущего и предыдущего контейнера (`logs`, `logs --previous`), состояние изнутри (`exec`, `debug`). Команды
проверены по справке kubectl 1.37.

## Базовый проход

```bash
kubectl get pods --selector=app.kubernetes.io/name=api -o wide
kubectl describe pod api-7d9c5b6f4-x2k8p
kubectl logs api-7d9c5b6f4-x2k8p --container=app --tail=100
kubectl logs api-7d9c5b6f4-x2k8p --container=app --previous
kubectl events --for pod/api-7d9c5b6f4-x2k8p
```

В `describe` важны три места:

- `State` и `Last State` каждого контейнера — причина (`Reason`) и код выхода прошлого запуска;
- `Conditions` — на каком шаге под остановился (`PodScheduled`, `Initialized`, `ContainersReady`, `Ready`);
- `Events` внизу — что делали планировщик и kubelet. События хранятся ограниченное время (по умолчанию час),
  поэтому у давно сломанного пода раздел может быть пуст.

`kubectl get pods -o wide` добавляет узел и IP: если проблемные поды на одном узле, дело в узле.

## Логи

```bash
kubectl logs deployment/api --all-pods=true --prefix --since=10m
kubectl logs --selector=app.kubernetes.io/name=api --all-containers=true --tail=50
kubectl logs api-7d9c5b6f4-x2k8p --container=app --follow --timestamps=true
kubectl logs api-7d9c5b6f4-x2k8p --container=migrate
kubectl logs job/orders-export-manual
```

- `--previous` — логи контейнера до последнего рестарта. При `CrashLoopBackOff` это единственный способ
  увидеть, с чем упал процесс: текущий контейнер ещё ничего не написал.
- Init-контейнер указывается через `--container` так же, как обычный.
- `kubectl logs deployment/api` без `--all-pods` берёт один произвольный под.
- kubectl показывает только то, что лежит на узле: после удаления пода или узла логов нет. История —
  в централизованном сборе (см. [logging](../../../observability/logging/index.md)).

## События

```bash
kubectl events --types=Warning
kubectl events --for deployment/api --watch
kubectl get events --sort-by=.lastTimestamp --all-namespaces
kubectl get events --field-selector reason=FailedScheduling
```

События есть не только у подов. Если подов нет вообще, причина записана у ReplicaSet (`FailedCreate`: квота,
admission webhook, LimitRange) или у Job/CronJob.

## Внутрь контейнера

```bash
kubectl exec -it api-7d9c5b6f4-x2k8p --container=app -- sh
kubectl exec api-7d9c5b6f4-x2k8p --container=app -- printenv
kubectl cp api-7d9c5b6f4-x2k8p:/tmp/dump.json ./dump.json --container=app
kubectl port-forward pod/api-7d9c5b6f4-x2k8p 8080:8080
```

`exec` не поможет, если контейнер падает или в образе нет shell (distroless). Тогда — ephemeral-контейнеры
(`kubectl debug`, stable с 1.25):

```bash
kubectl debug -it api-7d9c5b6f4-x2k8p --image=busybox:1.36 --target=app
kubectl debug api-7d9c5b6f4-x2k8p -it --copy-to=api-debug --container=app -- sh
kubectl debug api-7d9c5b6f4-x2k8p --copy-to=api-debug --set-image=app=registry.example.com/shop/api:1.4.1
kubectl debug node/worker-1 -it --image=busybox:1.36
kubectl debug -it api-7d9c5b6f4-x2k8p --image=busybox:1.36 --target=app --profile=netadmin
```

- Первая команда добавляет отладочный контейнер в работающий под. `--target` даёт общий process namespace с
  указанным контейнером: видны его процессы, а его файловая система доступна через `/proc/<pid>/root`. Сеть
  у контейнеров пода общая и без `--target`.
- `--copy-to` создаёт копию пода — с другой командой (вторая строка: shell вместо падающего entrypoint) или
  другим образом (третья). Метки и probes оригинала в копию по умолчанию не переносятся (есть флаги
  `--keep-labels`, `--keep-liveness`, `--keep-readiness`, `--keep-startup`), поэтому под Service она не
  попадает и liveness её не убивает. После отладки копию нужно удалить вручную.
- `debug node/…` запускает под в namespace-ах узла, файловая система узла смонтирована в `/host`.
- `--profile` задаёт права отладочного контейнера: `general` (дефолт в kubectl 1.37), `baseline`,
  `restricted`, `netadmin`, `sysadmin`. Для `tcpdump` нужен `netadmin` или `sysadmin`.
- Ephemeral-контейнер нельзя удалить из пода и нельзя перезапустить; он исчезнет вместе с подом.

## Ресурсы и выкат

```bash
kubectl top pod --containers --sort-by=cpu
kubectl top node
kubectl rollout status deployment/api --timeout=5m
kubectl rollout history deployment/api --revision=7
kubectl rollout undo deployment/api
kubectl get replicasets --selector=app.kubernetes.io/name=api
kubectl get pod api-7d9c5b6f4-x2k8p -o jsonpath='{.status.containerStatuses[*].lastState}'
kubectl auth can-i create pods/exec --namespace=shop
```

Зависший rollout: `rollout status` показывает, скольких реплик ждёт; `get replicasets` — старый и новый
ReplicaSet с числом готовых подов; дальше диагностируется под из нового ReplicaSet по таблице ниже.

## Состояние → причина → что проверить

| STATUS | Что это значит | Что проверить |
|---|---|---|
| `Pending`, событие `FailedScheduling` | планировщик не нашёл узел | текст события: `Insufficient cpu/memory` — requests больше свободного; `didn't match node affinity/selector`; `had untolerated taint`; `didn't satisfy topology spread`; непривязанный PVC |
| `ContainerCreating` дольше минуты | под на узле, контейнер не создан | событие `FailedMount` — нет ConfigMap/Secret/PVC; проблемы CNI (`FailedCreatePodSandBox`); долгая загрузка большого образа |
| `ImagePullBackOff` / `ErrImagePull` | образ не скачивается | опечатка в имени или теге; тег не запушен; нет `imagePullSecrets` для приватного registry; rate limit registry; текст ошибки — в событиях |
| `CreateContainerConfigError` | контейнер нельзя сконфигурировать | ссылка на несуществующий ConfigMap, Secret или ключ в `env`/`envFrom` |
| `Init:0/1`, `Init:CrashLoopBackOff` | не завершился init-контейнер | `logs --container=<init>`; чего он ждёт |
| `CrashLoopBackOff` | контейнер стартует и завершается, kubelet ждёт перед новой попыткой | `logs --previous`; код выхода в `Last State`; не убивает ли его liveness (событие `Killing … failed liveness probe`) |
| `RunContainerError` | runtime не смог запустить процесс | нет бинарника из `command`, нет прав на запуск, неверный `workingDir` |
| `Running`, но `READY 0/1` | не проходит readiness | событие `Readiness probe failed` с кодом ответа; порт и путь probe; зависимости приложения |
| `OOMKilled` (в `Last State`) | превышен `limits.memory` | `kubectl top`, график working set; лимит и настройки рантайма (см. [resources](../resources/index.md)) |
| `Evicted` | kubelet вытеснил под при нехватке ресурсов узла | `status.message` пода: какого ресурса не хватило; requests пода против потребления; `ephemeral-storage` |
| `Terminating` надолго | под удаляется, но не уходит | процесс игнорирует `SIGTERM` (ждать grace period); finalizer в `metadata.finalizers`; недоступен узел |
| `Completed` у пода Deployment | основной процесс завершился с кодом 0 | команда контейнера не долгоживущая; Deployment его перезапустит и получится `CrashLoopBackOff` |
| `Error` | контейнер завершился с ненулевым кодом, перезапуска не будет (Job, `restartPolicy: Never`) | `logs`, код выхода |

Коды выхода в `Last State`:

| Код | Значение |
|---|---|
| 0 | процесс завершился сам, без ошибки |
| 1, 2, 255 | ошибка приложения — смотреть логи |
| 126 / 127 | команда не исполняема / не найдена |
| 137 | 128 + 9, `SIGKILL`: OOM (тогда `Reason: OOMKilled`) либо процесс не завершился за grace period после `SIGTERM` |
| 143 | 128 + 15, `SIGTERM`: процесс завершился по сигналу, не обработав его как штатную остановку |

Про `CrashLoopBackOff`: задержка между попытками растёт от 10 секунд до 5 минут и сбрасывается после 10 минут
стабильной работы. Под в этом статусе не «завис» — он ждёт следующей попытки; `kubectl delete pod` даёт
новый под с задержкой, начинающейся заново.

Про образы: при фиксированном теге политика по умолчанию — `IfNotPresent`, при `:latest` или без тега —
`Always`. Перезаписанный в registry тег на узлах, где образ уже есть, не обновится — ещё один довод против
изменяемых тегов.

## Когда под в порядке, а сервис нет

```bash
kubectl get endpointslices --selector=kubernetes.io/service-name=api
kubectl get service api -o jsonpath='{.spec.selector}'
kubectl get pods --selector=app.kubernetes.io/name=api --show-labels
```

Пустой EndpointSlice при работающих подах — селектор Service не совпал с метками или поды не Ready. Дальше —
по разделу «Проверка из пода» в [networking](../networking/index.md).

## Полезные мелочи

```bash
kubectl explain deployment.spec.strategy.rollingUpdate
kubectl get pod api-7d9c5b6f4-x2k8p -o yaml
kubectl get pods --field-selector=status.phase!=Running --all-namespaces
kubectl get pods --sort-by='.status.containerStatuses[0].restartCount'
kubectl diff -f deployment.yaml
kubectl apply --dry-run=server -f deployment.yaml
```

`explain` показывает описание полей API прямо из кластера — быстрее, чем искать в документации, и точно для
версии сервера. `diff` и `--dry-run=server` прогоняют манифест через admission (квоты, webhook, валидация),
ничего не сохраняя.

## См. также

- [Pod lifecycle](../pod-lifecycle/index.md) — probes и завершение пода, от которых зависят статусы выше.
- [Workloads](../workloads/index.md) — команды `rollout` и ручной запуск CronJob.
- [Alerting](../../../observability/alerting/index.md) — чтобы о рестартах и Pending узнавать не из kubectl.

## Источники

- [Debug Pods](https://kubernetes.io/docs/tasks/debug/debug-application/debug-pods/)
- [Debug Running Pods](https://kubernetes.io/docs/tasks/debug/debug-application/debug-running-pod/)
- [kubectl Quick Reference](https://kubernetes.io/docs/reference/kubectl/quick-reference/)
- [kubectl debug](https://kubernetes.io/docs/reference/kubectl/generated/kubectl_debug/)
- [Pod Lifecycle](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/)
- [Images](https://kubernetes.io/docs/concepts/containers/images/)
- [Node-pressure Eviction](https://kubernetes.io/docs/concepts/scheduling-eviction/node-pressure-eviction/)
