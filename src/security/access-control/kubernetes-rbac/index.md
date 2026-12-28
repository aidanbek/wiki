# Kubernetes RBAC

RBAC решает, что субъект может делать **через API кластера**: читать секреты, менять Deployment, заходить в под. Доступ
пода к базе или соседнему сервису он не регулирует: это
[NetworkPolicy](../../../infrastructure/containerization/k8s/networking/index.md) и аутентификация самих сервисов.

Сверено с документацией Kubernetes (декабрь 2026). Манифесты в живом кластере не выполнялись.

## Объекты

| Объект | Область | Что задаёт |
|---|---|---|
| `Role` | namespace | Набор разрешений |
| `ClusterRole` | кластер | То же, плюс ресурсы без namespace (`nodes`, `namespaces`) |
| `RoleBinding` | namespace | Кому выдать `Role` или `ClusterRole` в этом namespace |
| `ClusterRoleBinding` | кластер | Кому выдать `ClusterRole` во всех namespace |

- Правила только разрешают и складываются. Запретить поверх разрешения нельзя.
- `RoleBinding` на `ClusterRole` даёт её права только в своём namespace. Так одну роль переиспользуют для многих команд.
- `roleRef` у привязки изменить нельзя: её удаляют и создают заново.

Субъекты: `User`, `Group`, `ServiceAccount`. Объектов «пользователь» и «группа» в кластере нет: имена приходят из
сертификата или токена OIDC. Права людям выдают группам провайдера, тогда увольнение закрывает доступ само.

## Готовые роли

| ClusterRole | Что даёт | Осторожно |
|---|---|---|
| `view` | Чтение большинства объектов, без Secret и ролей | — |
| `edit` | Изменение объектов, без ролей | Читает Secret и запускает поды под любым ServiceAccount namespace |
| `admin` | Всё в namespace, включая роли и привязки | Не меняет квоты и сам namespace |
| `cluster-admin` | Всё | Через `RoleBinding` — всё в одном namespace |

Разработчикам в production обычно хватает `view`:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: developers-view
  namespace: shop
subjects:
  - apiGroup: rbac.authorization.k8s.io
    kind: Group
    name: shop-developers
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: view
```

## Приложению API не нужен

Обычный бэкенд к API Kubernetes не обращается. Но под без указанного аккаунта получает `default` своего namespace, и его
токен монтируется в файловую систему. Если когда-то `default` выдали права «чтобы заработало», их получили все поды.

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: api
  namespace: shop
automountServiceAccountToken: false
```

- Отдельный ServiceAccount на каждое приложение, `default` прав не имеет.
- `automountServiceAccountToken: false` убирает токен из пода. Поле в спецификации пода важнее поля аккаунта.
- Токен нужен для входа во внешнюю систему, например Vault, — его запрашивают отдельно, через projected volume, со своим
  `audience` и сроком.

## Токены

| Вид | Срок | Когда |
|---|---|---|
| Смонтированный в под | Ограничен, kubelet обновляет сам | По умолчанию |
| `kubectl create token` | Ограничен | Разовый доступ, отладка |
| Secret типа `kubernetes.io/service-account-token` | Бессрочный | Избегать; с 1.24 сам не создаётся |

Приложение перечитывает файл токена, а не держит значение с момента старта: файл обновляется.

Утёкший бессрочный токен отзывают удалением его Secret. Их стоит найти заранее:

```bash
kubectl get secrets -A --field-selector type=kubernetes.io/service-account-token
```

## Роль для деплоя из CI

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: deployer
  namespace: shop
rules:
  - apiGroups: ["apps"]
    resources: ["deployments"]
    verbs: ["get", "list", "watch", "create", "update", "patch"]
  - apiGroups: ["apps"]
    resources: ["replicasets"]
    verbs: ["get", "list", "watch"]
  - apiGroups: [""]
    resources: ["services", "configmaps"]
    verbs: ["get", "list", "watch", "create", "update", "patch"]
  - apiGroups: [""]
    resources: ["pods", "pods/log", "events"]
    verbs: ["get", "list", "watch"]
```

- `apiGroups: [""]` — основная группа: поды, сервисы, секреты. Deployment живёт в `apps`. Ошибка в группе — самая частая
  причина `forbidden` при «правильной» роли.
- Подресурсы перечисляют отдельно: `pods` не включает `pods/log` и `pods/exec`.
- `delete` добавляют, только если инструмент действительно удаляет объекты.

Эта роль выглядит скромно, но **право создавать поды равно праву читать все Secret namespace**: под смонтирует любой из
них и запустится под любым ServiceAccount. Поэтому граница доверия — namespace, а не роль внутри него. Production и
стенды разводят по разным namespace или кластерам, а у CI для каждого — свои учётные данные.

Как джоб получает доступ — в
[GitLab CI: окружения и деплой](../../../tools-and-setup/ci-cd/gitlab-ci/environments-and-deploy/index.md).

## Права, которые опаснее, чем кажутся

| Право | Что даёт на деле |
|---|---|
| `list` или `watch` на `secrets` | Содержимое всех секретов, а не только имена |
| `create` на `pods`, `deployments`, `jobs` | Секреты namespace и права любого его ServiceAccount |
| `create` на `pods/exec` | Команды в контейнере, то есть его переменные и файлы |
| `get` на `nodes/proxy` | Выполнение команд в подах узла через kubelet, мимо журнала аудита |
| `create` на `serviceaccounts/token` | Токен любого аккаунта |
| `escalate`, `bind` на роли | Выдать себе права, которых нет |
| `impersonate` | Действовать от чужого имени |
| `create` на `persistentvolumes` | `hostPath`, то есть файловая система узла |
| `patch` на `namespaces` | Сменить метки и ослабить Pod Security Admission |
| `*` в `resources` или `verbs` | Ещё и всё, что появится в кластере позже |

Без `escalate` и `bind` API не даст создать роль или привязку с правами шире собственных.

Группу `system:masters` не используют для людей: она обходит RBAC целиком, и удалением привязок её права не отозвать.

### `resourceNames`

Ограничивает правило конкретными объектами:

```yaml
rules:
  - apiGroups: [""]
    resources: ["secrets"]
    resourceNames: ["api-secrets"]
    verbs: ["get"]
```

- Не работает для `create` верхнего уровня: имени ещё нет. `deletecollection` тоже не ограничить.
- `list` и `watch` пройдут, только если клиент сам передал `--field-selector=metadata.name=api-secrets`.
- Пустой список означает «все объекты», а не «ни одного».

## Проверка

```bash
kubectl auth can-i --list --namespace=shop
kubectl auth can-i get secrets --namespace=shop --as=system:serviceaccount:shop:deployer
kubectl auth can-i create pods/exec --namespace=shop --as=anna --as-group=shop-developers
kubectl get rolebindings,clusterrolebindings -A -o wide
```

`--as` требует права `impersonate`. Ответ `yes` или `no` удобно проверять в CI после изменения ролей: отрицательные
проверки («деплой не читает секреты напрямую») важнее положительных.

Разбор `forbidden`: сообщение API само называет всё нужное — субъект, глагол, ресурс, группу и namespace. Их и сверяют с
правилом; обычно не совпадает `apiGroups`, подресурс или namespace привязки.

## Ревизия раз в квартал

1. Кто привязан к `cluster-admin` и зачем.
2. Есть ли права у `default` и у группы `system:authenticated` сверх стандартных.
3. Роли со звёздочкой.
4. Кто читает `secrets` и создаёт поды в production.
5. Привязки к удалённым пользователям: новый человек с тем же именем унаследует права.
6. Бессрочные токены.

Роли и привязки хранят в git и применяют через
[GitOps](../../../infrastructure-as-code/gitops/index.md): история отвечает, кто и почему выдал доступ.
Срочный доступ выдают отдельной привязкой с известным сроком и удаляют после инцидента.

## См. также

- [RBAC](../rbac/index.md) — модель без привязки к Kubernetes.
- [ConfigMap и Secret](../../../infrastructure/containerization/k8s/configuration/index.md) — почему Secret не
  шифрование.
- [Container Security](../../infrastructure-security/container-security/index.md) — Pod Security Admission.
- [Журнал событий безопасности](../../security-logging/index.md) — журнал аудита API.

## Источники

- [Kubernetes: Using RBAC Authorization](https://kubernetes.io/docs/reference/access-authn-authz/rbac/)
- [Kubernetes: RBAC Good Practices](https://kubernetes.io/docs/concepts/security/rbac-good-practices/)
- [Kubernetes: Service Accounts](https://kubernetes.io/docs/concepts/security/service-accounts/)
- [Kubernetes: Configure Service Accounts for Pods](https://kubernetes.io/docs/tasks/configure-pod-container/configure-service-account/)
