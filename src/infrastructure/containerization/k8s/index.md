# Kubernetes (K8s)

Платформа оркестрации контейнеров на кластере машин. Ты декларативно описываешь желаемое состояние (сколько реплик,
какие образы, какая сеть), а Kubernetes приводит реальность к нему и удерживает: перезапускает упавшее, масштабирует,
выкатывает обновления.

Раздел написан с позиции разработчика сервиса: что написать в манифестах, чтобы сервис выкатывался без ошибок,
переживал обслуживание узлов и диагностировался. Администрирование кластера (установка, обновления
control plane) сюда не входит, но устройство кратко разобрано. Версионно-зависимые утверждения сверены с Kubernetes
1.37 (декабрь 2026).

## Разделы

- [Architecture](architecture/index.md) — компоненты, путь `kubectl apply`, taints, VPA, что переживёт кластер.
- [Workloads](workloads/index.md) — Deployment, StatefulSet, DaemonSet, Job, CronJob: что для чего, полные
  манифесты, `maxSurge`/`maxUnavailable`.
- [Pod lifecycle](pod-lifecycle/index.md) — фазы, liveness/readiness/startup probes, graceful shutdown,
  init- и sidecar-контейнеры, рекомендации для PHP-FPM и воркеров очереди.
- [Resources](resources/index.md) — requests и limits, QoS-классы, CPU throttling, OOMKilled, подбор значений.
- [Networking](networking/index.md) — Service, EndpointSlice, DNS, Ingress, Gateway API, NetworkPolicy.
- [Scaling and availability](scaling-and-availability/index.md) — HPA, PodDisruptionBudget, topology spread и
  их взаимодействие с rollout.
- [Configuration](configuration/index.md) — ConfigMap и Secret: env или файлы, обновление, почему Secret не
  шифрование.
- [Debugging](debugging/index.md) — шпаргалка `kubectl` и таблица «состояние → причина → что проверить».

## Ключевые объекты

- Pod — минимальная единица: один или несколько тесно связанных контейнеров с общей сетью и томами.
- Deployment — управляет жизненным циклом подов: реплики, rolling updates, откаты.
- Service — стабильная сетевая точка входа к набору подов (внутренняя балансировка).
- StatefulSet — для stateful-приложений (стабильные имена, хранилище); DaemonSet — по одному поду на узел.
- Job и CronJob — задачи, которые должны завершиться: разовые и по расписанию.
- ConfigMap и Secret — конфигурация отдельно от образа.

## Минимум для production-сервиса

Список того, без чего сервис формально работает, но ломается при первом выкате или обслуживании узла:

1. `resources.requests` у каждого контейнера, `limits.memory` равен request — [resources](resources/index.md).
2. `readinessProbe` (и `startupProbe` при медленном старте); liveness не зависит от внешних сервисов —
   [pod-lifecycle](pod-lifecycle/index.md).
3. Обработка `SIGTERM` и `preStop`-пауза для подов, принимающих трафик; `terminationGracePeriodSeconds` больше
   самого долгого запроса — [pod-lifecycle](pod-lifecycle/index.md).
4. Не меньше двух реплик, `maxUnavailable: 0` при выкате, PodDisruptionBudget и распределение по узлам —
   [scaling-and-availability](scaling-and-availability/index.md).
5. Фиксированный тег образа и механизм перезапуска при изменении конфигурации —
   [configuration](configuration/index.md).

## Когда использовать / подводные камни

- Самовосстановление и rolling updates «из коробки» — индустриальный стандарт для cloud-native.
- Авто-масштабирование требует донастройки: HPA нужны metrics-server и `resources.requests`, масштабирование узлов —
  отдельный компонент (Cluster Autoscaler, Karpenter).
- Высокий порог входа и операционная сложность: для одного маленького сервиса это overkill.
- Декларативность требует дисциплины: конфигурация (YAML) — это и есть источник истины, правки руками разъезжаются.

## См. также

- [Helm](../../../infrastructure-as-code/helm/index.md) — шаблонизация и пакетирование манифестов.
- [GitOps](../../../infrastructure-as-code/gitops/index.md) — доставка манифестов в кластер из Git.
- [Rolling](../../deployment/strategies/rolling/index.md) — стратегия выката по умолчанию.
- [Traefik](../../web-servers/traefik/index.md) — ingress-контроллер и реализация Gateway API.
- [Service discovery](../../../distributed-systems/service-discovery/index.md) — обнаружение сервисов в целом.

## Источники

- [Kubernetes Releases](https://kubernetes.io/releases/)
- [Deployments](https://kubernetes.io/docs/concepts/workloads/controllers/deployment/)
- [Pod Lifecycle](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/)
- [Feature Gates](https://kubernetes.io/docs/reference/command-line-tools-reference/feature-gates/)
