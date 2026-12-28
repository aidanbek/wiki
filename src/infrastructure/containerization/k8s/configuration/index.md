# Configuration: ConfigMap и Secret

ConfigMap и Secret отделяют конфигурацию от образа: один образ едет через все окружения, а отличия приходят
из объектов кластера. Устроены они почти одинаково; разница — в том, как с ними обращается кластер, а не в
защищённости данных. Сверено с документацией Kubernetes 1.37.

## Манифесты

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: api-config
data:
  APP_ENV: production
  LOG_LEVEL: info
  feature-flags.json: |
    {"new_checkout": true}
---
apiVersion: v1
kind: Secret
metadata:
  name: api-secrets
type: Opaque
stringData:
  DB_PASSWORD: change-me
---
apiVersion: v1
kind: Pod
metadata:
  name: config-demo
spec:
  containers:
    - name: app
      image: registry.example.com/shop/api:1.4.2
      envFrom:
        - configMapRef:
            name: api-config
      env:
        - name: DB_PASSWORD
          valueFrom:
            secretKeyRef:
              name: api-secrets
              key: DB_PASSWORD
      volumeMounts:
        - name: flags
          mountPath: /etc/app/flags
          readOnly: true
        - name: credentials
          mountPath: /etc/app/secrets
          readOnly: true
  volumes:
    - name: flags
      configMap:
        name: api-config
        items:
          - key: feature-flags.json
            path: feature-flags.json
    - name: credentials
      secret:
        secretName: api-secrets
        defaultMode: 0400
```

- ConfigMap и Secret должны лежать в том же namespace, что и под. Лимит размера каждого — 1 MiB.
- `stringData` принимает обычные строки, `data` — base64; при совпадении ключей побеждает `stringData`. В
  ответе API всегда `data`.
- `envFrom` берёт все ключи объекта без разбора, поэтому «файловые» ключи вроде `feature-flags.json` лучше
  держать в отдельном ConfigMap. Значение из `env` перекрывает одноимённое из `envFrom`.
- Под, который ссылается на несуществующий ConfigMap, Secret или ключ, не стартует: контейнер висит в
  `CreateContainerConfigError`, а для тома — в `ContainerCreating` с событием `FailedMount`. Ссылку можно
  пометить `optional: true`.

## Env или файлы

| | Переменные окружения | Файлы в volume |
|---|---|---|
| Обновление при изменении объекта | нет, только рестарт пода | да, с задержкой |
| Видимость | наследуются дочерними процессами, читаются из `/proc/<pid>/environ` | только по пути, права задаются `defaultMode` |
| Риск утечки | дампы окружения в отчётах об ошибках, отладочные страницы, логи старта | ниже: нужно явно прочитать файл |
| Удобство | привычно для 12-factor и фреймворков | приложение должно уметь читать файл |
| Структурированные данные | неудобно | естественно: JSON, YAML, сертификаты |

Практика: несекретные скалярные настройки — в env; сертификаты, ключи, многострочные конфиги и всё, что
нужно менять без рестарта, — файлами. Секреты в env допустимы, если приложение иначе не умеет, но тогда
ротация означает рестарт всех подов.

## Обновление без рестарта и с ним

Изменение ConfigMap или Secret не меняет `spec.template` Deployment, поэтому rollout не запускается.

Файлы в volume kubelet обновляет сам. Задержка — до периода синхронизации kubelet (`syncFrequency`,
дефолт 1 минута) плюс задержка кэша; стратегия отслеживания по умолчанию — `Watch`. Ограничения:

- том, смонтированный через `subPath`, обновлений не получает никогда;
- приложение должно перечитать файл само: следить за каталогом или перечитывать по таймеру. Большинство
  приложений читают конфигурацию один раз при старте, и для них обновление файла ничего не меняет;
- разные поды увидят новое значение в разное время — в течение минуты работают обе версии конфигурации.

Переменные окружения фиксируются при старте контейнера. Чтобы применить новое значение, нужен выкат:

```bash
kubectl rollout restart deployment/api
kubectl rollout status deployment/api
```

Чтобы не полагаться на ручной шаг, изменение конфигурации делают изменением шаблона пода:

- в [Helm](../../../../infrastructure-as-code/helm/index.md) — аннотация пода с хэшем отрендеренного ConfigMap
  (`checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}`);
- в Kustomize — `configMapGenerator`, который добавляет хэш содержимого в имя объекта и подставляет его во
  все ссылки;
- вручную — версия в имени (`api-config-v7`) и правка ссылки в Deployment.

Второй и третий способы дают ещё и откат: старая ревизия Deployment ссылается на старый, всё ещё
существующий ConfigMap. С аннотацией-хэшем `rollout undo` вернёт старый шаблон, но ConfigMap останется новым.

`immutable: true` (stable с 1.21) запрещает менять данные объекта — только удалить и создать заново. Хорошо
сочетается с версией в имени: защищает от случайной правки «на живую» и снимает с kubelet необходимость
следить за объектом.

Для PHP/Laravel отдельная оговорка: при закэшированной конфигурации (`php artisan config:cache`) значения
окружения читаются один раз в момент построения кэша. Если кэш собран при сборке образа, env из кластера
в него не попадёт; кэш строят при старте контейнера.

## Почему Secret — не шифрование

`data` в Secret — это base64, то есть кодирование, а не защита:

```bash
kubectl get secret api-secrets -o jsonpath='{.data.DB_PASSWORD}' | base64 --decode
```

Что на самом деле отличает Secret от ConfigMap:

- kubelet хранит смонтированные Secret в `tmpfs`, на диск узла они не пишутся;
- значения не показываются в `kubectl describe` и `kubectl get` без `-o yaml`/`-o json`;
- доступ можно разграничить RBAC отдельно от остальных ресурсов.

Чего Secret не даёт:

- По умолчанию API-сервер хранит объекты в etcd открытым текстом. Шифрование at rest включается отдельно
  (`EncryptionConfiguration`, предпочтительно KMS-провайдер) и администратором кластера, а не приложением.
- Любой, кто может создать под в namespace, может смонтировать любой Secret этого namespace и прочитать его.
  Права `get`/`list`/`watch` на secrets дают то же самое напрямую.
- Манифест Secret в Git — это пароль в Git, закодированный base64.
- Ротации, аудита чтения и срока жизни у Secret нет.

Минимум гигиены: шифрование at rest включено, RBAC на secrets выдан поимённо (`resourceNames`), а не на весь
namespace, сервисные аккаунты приложений прав на чтение secrets не имеют вовсе — под получает свои секреты
через kubelet, а не через API. Роли и опасные права — в
[Kubernetes RBAC](../../../../security/access-control/kubernetes-rbac/index.md).

## Что использовать поверх

| Инструмент | Модель | Когда |
|---|---|---|
| Sealed Secrets | в Git лежит зашифрованный объект, контроллер в кластере расшифровывает его в Secret | GitOps без внешнего хранилища |
| SOPS | значения в YAML шифруются ключом KMS/age, расшифровка на этапе доставки | то же, шифрование не привязано к кластеру |
| External Secrets Operator | оператор синхронизирует Secret из Vault или облачного менеджера секретов | источник правды — внешнее хранилище |
| Secrets Store CSI Driver | секрет монтируется файлом прямо из хранилища, объект Secret можно не создавать | секрет не должен попадать в etcd |
| Vault Agent / динамические секреты | приложение получает короткоживущие учётные данные | нужны ротация и аудит |

Первые два решают только задачу «как хранить секрет в Git», в кластере остаётся обычный Secret. Подробнее о
хранилищах и ротации — в [secrets management](../../../secrets-management/index.md),
[Vault](../../../secrets-management/vault/index.md) и [rotation](../../../secrets-management/rotation/index.md);
о доставке манифестов — в [GitOps](../../../../infrastructure-as-code/gitops/index.md).

## Команды

```bash
kubectl create configmap api-config --from-env-file=.env.production --dry-run=client -o yaml
kubectl create secret generic api-secrets --from-literal=DB_PASSWORD=change-me --dry-run=client -o yaml
kubectl get configmap api-config -o yaml
kubectl exec api-7d9c5b6f4-x2k8p -- printenv APP_ENV
kubectl exec api-7d9c5b6f4-x2k8p -- ls -l /etc/app/flags
kubectl auth can-i get secrets --as=system:serviceaccount:shop:api --namespace=shop
```

`--dry-run=client -o yaml` генерирует манифест локально, не создавая объект. В смонтированном каталоге файлы —
это символические ссылки на служебный каталог `..data`; kubelet обновляет содержимое, переключая эту ссылку,
поэтому все ключи объекта меняются одновременно.

## См. также

- [Env variables](../../../secrets-management/env-variables/index.md) — конфигурация через окружение вне Kubernetes.
- [Workloads](../workloads/index.md) — что запускает rollout, а что нет.
- [Debugging](../debugging/index.md) — `CreateContainerConfigError` и другие состояния.

## Источники

- [ConfigMaps](https://kubernetes.io/docs/concepts/configuration/configmap/)
- [Secrets](https://kubernetes.io/docs/concepts/configuration/secret/)
- [Good practices for Kubernetes Secrets](https://kubernetes.io/docs/concepts/security/secrets-good-practices/)
- [Encrypting Confidential Data at Rest](https://kubernetes.io/docs/tasks/administer-cluster/encrypt-data/)
- [Kubelet Configuration (v1beta1)](https://kubernetes.io/docs/reference/config-api/kubelet-config.v1beta1/)
