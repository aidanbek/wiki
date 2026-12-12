# Pod lifecycle: probes и graceful shutdown

Две вещи, от которых зависит, увидит ли пользователь ошибку при выкате: когда под начинает получать трафик
(probes) и как он перестаёт его получать (termination). Дефолты сверены с документацией Kubernetes 1.37.

## Фазы пода и состояния контейнера

Фаза пода (`status.phase`) — грубая сводка: `Pending` (принят, но не все контейнеры созданы: ждёт планировщик,
образ или init-контейнеры), `Running`, `Succeeded`, `Failed`, `Unknown` (нет связи с узлом).
Состояние контейнера — `Waiting`, `Running`, `Terminated`, у первого и последнего есть `reason`.

Колонка STATUS в `kubectl get pods` — не фаза, а смесь фазы и причины: под в `CrashLoopBackOff` имеет фазу
`Running`, а контейнер в нём — `Waiting`. Расшифровка статусов — в [debugging](../debugging/index.md).

`restartPolicy` пода — `Always` (дефолт, единственный вариант для Deployment), `OnFailure`, `Never`. Упавший
контейнер kubelet перезапускает с задержкой 10s, 20s, 40s… до 5 минут; счётчик сбрасывается, когда контейнер
проработал 10 минут без сбоев. Это и есть `CrashLoopBackOff`: под не «завис», он ждёт следующей попытки.

Условия пода (`status.conditions`) идут по порядку: `PodScheduled` → `Initialized` (init-контейнеры
завершились) → `ContainersReady` → `Ready`. В EndpointSlice под попадает как ready только с `Ready=True`.

## Три probe

| Probe | Вопрос | При провале |
|---|---|---|
| `startupProbe` | приложение запустилось? | контейнер убивается и перезапускается; до успеха liveness и readiness не выполняются |
| `readinessProbe` | можно слать трафик? | под убирается из EndpointSlice всех Service; контейнер не трогают |
| `livenessProbe` | процесс завис? | контейнер убивается и перезапускается |

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: probes-demo
spec:
  containers:
    - name: app
      image: registry.example.com/shop/api:1.4.2
      ports:
        - name: http
          containerPort: 8080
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
        timeoutSeconds: 2
        failureThreshold: 2
      livenessProbe:
        httpGet:
          path: /healthz
          port: http
        periodSeconds: 10
        timeoutSeconds: 2
        failureThreshold: 3
```

Параметры (одинаковы для всех трёх):

| Поле | Дефолт | Смысл |
|---|---|---|
| `initialDelaySeconds` | 0 | пауза перед первой проверкой; при наличии startup probe отсчитывается после её успеха |
| `periodSeconds` | 10 | интервал проверок, минимум 1 |
| `timeoutSeconds` | 1 | таймаут одной проверки |
| `failureThreshold` | 3 | сколько провалов подряд считаются отказом |
| `successThreshold` | 1 | сколько успехов подряд возвращают статус; для liveness и startup — только 1 |

Арифметика для манифеста выше: на старт даётся `30 × 2 = 60` секунд; под с проблемой перестаёт получать
трафик через `2 × 5 = 10` секунд; зависший процесс перезапустится через `3 × 10 = 30` секунд. HTTP-проверка
успешна при коде от 200 до 399; запрос делает kubelet с узла на IP пода с `User-Agent: kube-probe/<версия>`.
Механизмы: `httpGet`, `tcpSocket`, `grpc` (stable с 1.27, стандартный gRPC Health Checking), `exec`.

Как принимать решения:

- Медленный старт лечат `startupProbe`, а не большим `initialDelaySeconds` у liveness: фиксированная пауза
  одинаково тормозит и быстрый старт, а после неё зависание всё равно ловится по обычным правилам.
- Liveness не должна ходить во внешние зависимости (БД, Redis, соседний сервис). Иначе короткий сбой БД
  перезапустит все реплики разом, и они вернутся в момент, когда БД и так тяжело. Документация называет это
  прямо: неверная liveness probe ведёт к каскадным отказам. Если процесс при фатальной ошибке сам завершается,
  liveness можно не ставить вовсе — рестарт обеспечит `restartPolicy`.
- Readiness проверяет то, без чего под не может обслужить запрос. Но если зависимость общая для всех реплик,
  её падение уберёт из балансировки все поды сразу, и клиент получит отказ соединения вместо осмысленной
  ошибки. Для общей БД часто честнее отвечать `200` в readiness и отдавать `503` из приложения.
- Readiness и liveness независимы: liveness не ждёт, пока под станет ready. Рабочий шаблон из документации —
  один дешёвый endpoint для обеих, но с большим `failureThreshold` у liveness: под сначала выводится из
  трафика и только потом перезапускается.
- `timeoutSeconds: 1` по умолчанию мало для endpoint под нагрузкой: пауза GC или занятые воркеры дают
  ложные провалы. Симптом — рестарты в пике нагрузки с событием `Liveness probe failed` и текстом
  `context deadline exceeded`.
- `exec`-probe при каждом запуске порождает процессы в контейнере; при коротком периоде и большом числе подов
  это заметная нагрузка на узел.
- Readiness работает всю жизнь контейнера, а не только при старте — ею можно временно снять под с трафика.

## Завершение пода

`kubectl delete pod`, выкат, drain узла, scale down — всё идёт по одной схеме:

1. API-сервер ставит поду `deletionTimestamp`; под виден как `Terminating`. С этого момента идёт
   `terminationGracePeriodSeconds` (дефолт 30).
2. Одновременно и независимо происходят две вещи. Kubelet запускает `preStop`-hook, а после его завершения
   шлёт `SIGTERM` процессу с PID 1 в каждом контейнере. Control plane помечает endpoint в EndpointSlice как
   `terminating` (при этом `ready: false`), и kube-proxy на узлах, ingress-контроллеры и балансировщики
   перестраивают свои правила.
3. По истечении grace period оставшимся процессам отправляется `SIGKILL`.

Гонка в пункте 2 — главная причина 502 при выкате: приложение уже получило `SIGTERM` и закрыло listen-сокет,
а часть прокси ещё не узнала, что под выведен, и шлёт на него новые соединения. Порядок между этими ветками
не гарантирован, поэтому лечение — задержка перед остановкой:

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: shutdown-demo
spec:
  terminationGracePeriodSeconds: 45
  containers:
    - name: app
      image: registry.example.com/shop/api:1.4.2
      lifecycle:
        preStop:
          sleep:
            seconds: 10
```

- Действие `sleep` в hook — stable с 1.34 и не требует бинарника `sleep` в образе. На старых кластерах —
  `exec: {command: ["sleep", "10"]}`.
- `preStop` входит в grace period. Бюджет: `terminationGracePeriodSeconds ≥ preStop + самый долгий запрос +
  запас`. Если hook ещё выполняется, когда время вышло, kubelet даёт разовые 2 секунды и убивает контейнер.
- `SIGTERM` получает PID 1. Если в образе `CMD` в shell-форме (`CMD php artisan …`), PID 1 — это `sh`,
  который сигнал дочернему процессу не передаёт: приложение ничего не узнает и будет убито по `SIGKILL`
  через весь grace period. Симптом — каждый под завершается ровно `terminationGracePeriodSeconds`. Лечение —
  exec-форма `CMD ["php", "artisan", …]` или `exec` в entrypoint-скрипте.
- Сигнал остановки берётся из `STOPSIGNAL` образа. Поле `lifecycle.stopSignal` в манифесте на 1.37 всё ещё
  под feature gate `ContainerStopSignals` (alpha с 1.33), рассчитывать на него нельзя.
- `preStop` не вызывается, если контейнер уже завершился сам, и не гарантирует ровно один вызов.
- Долгоживущие соединения (WebSocket, SSE, HTTP keep-alive от прокси) исключение из endpoints не рвёт. Их
  закрывает само приложение после `SIGTERM`.
- `kubectl delete pod --grace-period=0 --force` удаляет объект из API, не дожидаясь подтверждения от узла.
  Процесс может продолжать работать; для StatefulSet это риск двух экземпляров с одним identity.

## Init- и sidecar-контейнеры

Init-контейнеры выполняются по одному, по порядку, каждый до успешного завершения, и только потом стартуют
основные. Probes у них нет. При рестарте пода они выполняются заново, поэтому должны быть идемпотентны.
Эффективный request пода — максимум из наибольшего init-контейнера и суммы основных: тяжёлый init-контейнер
резервирует ресурсы узла на всё время жизни пода.

Применять: дождаться зависимости, подготовить файлы в общий `emptyDir`, прогреть кэш. Не применять для миграций
БД при нескольких репликах — см. [workloads](../workloads/index.md).

Sidecar — это init-контейнер с `restartPolicy: Always` (stable с 1.33). Он стартует до основных контейнеров,
работает всё время жизни пода, поддерживает probes, не мешает завершиться Job и получает `SIGTERM` после
остановки основных контейнеров — в порядке, обратном объявлению. До этого прокси-контейнер, объявленный
в `containers`, мог умереть раньше приложения и оборвать его исходящие соединения.

## PHP-FPM и воркер очереди

PHP-FPM с nginx в одном поде:

- Официальный образ `php:*-fpm` задаёт `STOPSIGNAL SIGQUIT` — для FPM это мягкая остановка. Чтобы мастер
  дождался воркеров, выполняющих запросы, в конфиге FPM нужен `process_control_timeout` больше нуля
  (дефолт 0) и меньше grace period.
- `preStop.sleep` ставят на контейнер nginx: он должен принимать соединения, пока под не исчезнет из
  балансировки. FPM при этом должен пережить nginx, иначе in-flight запросы получат 502 — проще всего
  объявить nginx основным контейнером, а FPM — sidecar-ом, тогда порядок остановки обеспечит kubelet.
- Для probes у FPM есть `ping.path` (ответ `pong` с кодом 200) и `pm.status_path`; оба по умолчанию
  выключены. FPM говорит по FastCGI, поэтому `httpGet` направляют на nginx с отдельным `location` для ping.
  Такая проверка показывает, что FPM принимает запросы и есть свободный воркер, но не что приложение работает.
- Исчерпание `pm.max_children` выглядит как таймауты readiness под нагрузкой: поды по очереди выпадают
  из балансировки, оставшимся становится хуже. Число воркеров считают от `limits.memory`
  (см. [resources](../resources/index.md)), а не оставляют дефолтным.

Воркер очереди (`php artisan queue:work`):

- HTTP-порта нет, значит, readiness не нужна: в Service он не участвует. Liveness — только если есть надёжный
  признак зависания (например, файл-heartbeat и `exec`-проверка его возраста); иначе лучше без неё.
- По документации Laravel воркер, получив `SIGTERM`, `SIGQUIT` или `SIGINT`, дорабатывает текущую задачу и
  выходит. Отсюда правило: `terminationGracePeriodSeconds` больше `--timeout` воркера (дефолт 60 секунд), а
  `--timeout` на несколько секунд меньше `retry_after` соединения. Иначе задача будет убита посередине и
  выполнится повторно — обработчики должны быть идемпотентны
  (см. [idempotency](../../../async-processing/patterns/idempotency/index.md)).
- `preStop.sleep` воркеру не нужен: трафик к нему не маршрутизируется, задержка только замедлит выкат.
- Роль [Supervisor](../../../process-management/supervisor/index.md) в кластере выполняют kubelet
  (перезапуск) и Deployment (число процессов): один воркер — один контейнер.

## См. также

- [Networking](../networking/index.md) — EndpointSlice и условия `ready`/`serving`/`terminating`.
- [Scaling and availability](../scaling-and-availability/index.md) — PodDisruptionBudget при drain узлов.
- [Zero-downtime deployment](../../../deployment/strategies/zero-downtime/index.md) — требования к выкладке в целом.
- [PHP runtime](../../../../languages/php/runtime/index.md) — пул процессов PHP-FPM и его настройки.
- [Laravel queues](../../../../languages/php/laravel/queues/index.md) — воркеры, таймауты и повторы.

## Источники

- [Pod Lifecycle](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/)
- [Pod Termination](https://kubernetes.io/docs/concepts/workloads/pods/pod-termination/)
- [Liveness, Readiness, and Startup Probes](https://kubernetes.io/docs/concepts/workloads/pods/probes/)
- [Container Lifecycle Hooks](https://kubernetes.io/docs/concepts/containers/container-lifecycle-hooks/)
- [Sidecar Containers](https://kubernetes.io/docs/concepts/workloads/pods/sidecar-containers/)
- [Init Containers](https://kubernetes.io/docs/concepts/workloads/pods/init-containers/)
- [PHP: FPM configuration](https://www.php.net/manual/en/install.fpm.configuration.php)
- [Laravel: Queues](https://laravel.com/docs/13.x/queues)
