# Бэкапы Kubernetes и объектного хранилища

Что составляет состояние кластера Kubernetes и чем его восстанавливать: снимок etcd, манифесты в git, Velero,
снапшоты томов. Вторая половина — защита самого объектного хранилища, в котором лежат и пользовательские файлы,
и все остальные бэкапы. Работа с объектами кластера — в [разделе k8s](../../containerization/k8s/index.md). Сверено
с документацией etcd 3.6, Kubernetes, Velero 1.19 и Amazon S3; команды на стенде не выполнялись.

## Из чего состоит состояние кластера

| Что | Где живёт | Чем восстанавливается |
|---|---|---|
| объекты API: Deployment, Service, Ingress, ConfigMap, RBAC, CRD | etcd | git (GitOps) — основной путь; Velero или снимок etcd — запасной |
| Secret | etcd | хранилище секретов (Vault, External Secrets) либо зашифрованные манифесты (SOPS, Sealed Secrets) |
| объекты, созданные не из git: сертификаты cert-manager, выданные PVC, ресурсы операторов | etcd | Velero; часть пересоздаётся контроллерами |
| данные в томах (PVC) | система хранения | средство приложения (бэкап БД); CSI-снапшот; Velero с выгрузкой данных |
| образы контейнеров | registry | registry — отдельная система со своим бэкапом или репликацией |
| конфигурация control plane, сертификаты и ключи кластера | узлы control plane (`/etc/kubernetes/pki`) | копия файлов; в managed Kubernetes — забота провайдера |

Базы данных в томах копируют средствами самих баз: снапшот тома PostgreSQL даёт crash-consistent копию без PITR
и без проверки, см. [postgresql](../postgresql/index.md).

## Манифесты в git

При GitOps (см. [gitops](../../../infrastructure-as-code/gitops/index.md)) git — первичный способ восстановления:
новый кластер, установка Argo CD или Flux, синхронизация. Это одновременно и бэкап, и регулярно проверяемая
процедура — каждое развёртывание её частично исполняет.

Чего в git нет, и что нужно закрыть отдельно:

- секретов в открытом виде — нужен путь их восстановления, не зависящий от погибшего кластера. Ключ Sealed Secrets
  живёт в самом кластере: без его копии зашифрованные манифесты в git не расшифровать;
- данных томов;
- объектов, созданных руками (`kubectl apply` с ноутбука, `kubectl edit`): после восстановления их не будет;
- состояния, накопленного контроллерами: выпущенные сертификаты (перевыпуск упрётся в лимиты ACME), статусы
  кастомных ресурсов;
- порядка установки: CRD раньше ресурсов, операторы раньше их кластеров, ingress-контроллер раньше Ingress.

Проверка полноты — развернуть кластер с нуля из git на стенде и посмотреть, чего не хватило.

## etcd

Актуально для кластеров, где control plane свой (kubeadm, k3s, bare metal). В managed Kubernetes доступа к etcd
нет — остаются git и Velero.

Снимок:

```bash
ETCDCTL_API=3 etcdctl --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /backup/etcd/snapshot-$(date +%Y%m%dT%H%M).db

etcdutl --write-out=table snapshot status /backup/etcd/snapshot-20261213T0300.db
```

- Снимок снимается с одного работающего члена кластера и содержит всё состояние Kubernetes, включая Secret.
  Если шифрование Secret at rest не включено, они лежат в снимке открытым текстом; если включено — ключ из
  `EncryptionConfiguration` нужно хранить отдельно, без него снимок не прочитать.
- `etcdctl snapshot save` добавляет к файлу хеш целостности, `etcdutl snapshot restore` его проверяет. Копия файла
  `member/snap/db` из каталога данных хеша не имеет (восстановление только с `--skip-hash-check`) и может не
  содержать последних записей из WAL.
- Начиная с etcd 3.6 `etcdctl` только снимает снимок; `status` и `restore` — в `etcdutl`.
- Вместе со снимком копируют `/etc/kubernetes/pki` и манифесты static pod'ов: без CA кластера восстановленное
  состояние не примет ни один существующий kubelet.

Восстановление — всегда новый логический кластер etcd: member ID и cluster ID перезаписываются.

```bash
etcdutl snapshot restore /backup/etcd/snapshot-20261213T0300.db \
  --name cp1 \
  --data-dir /var/lib/etcd-restore \
  --initial-cluster cp1=https://10.0.0.11:2380,cp2=https://10.0.0.12:2380,cp3=https://10.0.0.13:2380 \
  --initial-cluster-token etcd-restore-20261213 \
  --initial-advertise-peer-urls https://10.0.0.11:2380 \
  --bump-revision 1000000000 --mark-compacted
```

Порядок для Kubernetes:

1. Остановить **все** экземпляры kube-apiserver: восстановление etcd под работающим API-сервером запрещено
   документацией.
2. На каждом узле control plane выполнить `etcdutl snapshot restore` из одного и того же файла со своими `--name`
   и `--initial-advertise-peer-urls`.
3. Направить etcd на новый каталог данных (в kubeadm — `hostPath` тома `etcd-data` в
   `/etc/kubernetes/manifests/etcd.yaml` и `etcd.local.dataDir` в ConfigMap `kubeadm-config`).
4. Запустить etcd, затем API-серверы.
5. Перезапустить kube-scheduler, kube-controller-manager и kubelet, чтобы они не работали по устаревшему кэшу.

`--bump-revision` с `--mark-compacted` нужны, потому что контроллеры и kubelet помнят ревизии, которые были после
момента снимка: без сдвига их watch'и получат «прошлое» и кэши разойдутся с хранилищем.

После восстановления кластер возвращается к состоянию на момент снимка, а реальность — нет: поды, созданные
позже, продолжают работать на узлах, тома, выданные позже, существуют в системе хранения, но в API их нет. Их
находят и удаляют или импортируют вручную. Поэтому восстановление etcd — мера на случай потери кворума
(кластер из N членов переживает потерю `(N-1)/2`), а не способ откатить неудачное изменение.

## Velero

Velero копирует объекты API в объектное хранилище и, если нужно, данные томов. Работает и в managed-кластерах.
Версия 1.19; путь Restic для копирования томов в ней удалён полностью (копии, сделанные через Restic, не
восстанавливаются), остался Kopia.

```bash
velero install --provider aws --plugins velero/velero-plugin-for-aws:<версия> \
  --bucket shop-k8s-backup --backup-location-config region=kz-ala-1,s3ForcePathStyle=true,s3Url=https://s3.example.com \
  --secret-file ./credentials-velero --features=EnableCSI --use-node-agent

velero schedule create daily --schedule="CRON_TZ=Asia/Almaty 0 3 * * *" --ttl 336h0m0s \
  --include-namespaces shop,monitoring --snapshot-move-data

velero backup create before-upgrade --include-namespaces shop --snapshot-move-data --wait
velero backup describe before-upgrade --details
velero backup logs before-upgrade
```

| Способ копирования томов | Как работает | Свойства |
|---|---|---|
| CSI-снапшот | `VolumeSnapshot` в системе хранения | быстро; снимок остаётся в той же системе хранения, что и том |
| CSI-снапшот + data mover (`--snapshot-move-data`) | снимок → чтение из него → выгрузка в объектное хранилище, снимок удаляется | копия на момент времени и вне системы хранения; рекомендуемый вариант |
| file-system backup (`--default-volumes-to-fs-backup`) | Kopia читает живой том с узла | не привязан к CSI, но копия не на единый момент времени |

- Срок хранения по умолчанию — 30 дней (`--ttl`); по истечении удаляются объект бэкапа, файлы в хранилище
  и снапшоты.
- Бэкап кластера не строго атомарен: объекты, изменённые во время копирования, могут не попасть.
- Источник правды для Velero — объектное хранилище: в новом кластере с тем же бакетом объекты `Backup` появляются
  сами. На этом строится и восстановление в другой кластер, и миграция.
- Имена бэкапов расписания — `<расписание>-<YYYYMMDDhhmmss>`; внеплановый запуск —
  `velero backup create --from-schedule daily`.
- Объект исключается меткой `velero.io/exclude-from-backup=true`.
- Встроенный data mover шифрует репозиторий Kopia общим статическим ключом: всякий, у кого есть доступ к бакету,
  может расшифровать данные. Защита — права на бакет и серверное шифрование.
- В 1.19 появился блочный data mover (`--data-mover velero-block`) с инкрементами через CSI Changed Block
  Tracking; при недоступных метаданных он откатывается к полной копии.

Восстановление:

```bash
velero backup get
velero restore create --from-backup daily-20261213030000 --include-namespaces shop --wait
velero restore create --from-backup daily-20261213030000 --namespace-mappings shop:shop-restore
velero restore describe <имя> --details
```

- Существующие объекты Velero не трогает: пропускает и идёт дальше. `--existing-resource-policy=update` включает
  обновление. Значит, «восстановление поверх» испорченного namespace ничего не исправит — его сначала удаляют либо
  восстанавливают в другой namespace.
- Порядок: CRD, namespaces, StorageClass, снапшоты, PV и PVC, затем RBAC, Secret, ConfigMap, поды, сервисы.
- Поле `status` удаляется, автоматически назначенные NodePort сбрасываются (`--preserve-nodeports` сохраняет).
- Группа и версия API из бэкапа должны обслуживаться целевым кластером: бэкап, снятый до обновления Kubernetes
  с удалёнными API, в новый кластер не восстановится.
- На время восстановления хранилище бэкапов переводят в режим только для чтения, чтобы расписание не удалило
  и не перезаписало копии.

Velero не заменяет бэкап базы: для подов с PostgreSQL и Redis в том попадает состояние файлов на момент снимка,
без гарантий со стороны приложения. Хуки (`pre.hook.backup.velero.io/command` в аннотациях пода) позволяют
выполнить команду перед снимком, но для баз правильнее исключить их тома из Velero и полагаться на бэкап БД.

## Снапшоты PVC

`VolumeSnapshot`, `VolumeSnapshotContent`, `VolumeSnapshotClass` — CRD группы `snapshot.storage.k8s.io/v1`, не часть
ядра API: нужны snapshot controller и CSI-драйвер с поддержкой снапшотов.

```yaml
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshotClass
metadata:
  name: csi-retain
driver: csi.example.com
deletionPolicy: Retain
---
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshot
metadata:
  name: uploads-20261213
  namespace: shop
spec:
  volumeSnapshotClassName: csi-retain
  source:
    persistentVolumeClaimName: uploads
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: uploads-restored
  namespace: shop
spec:
  storageClassName: fast
  dataSource:
    name: uploads-20261213
    kind: VolumeSnapshot
    apiGroup: snapshot.storage.k8s.io
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 50Gi
```

- `deletionPolicy: Delete` удаляет снимок в системе хранения вместе с объектом `VolumeSnapshot`; `Retain`
  оставляет. Для бэкапов — `Retain`, иначе удаление namespace уничтожит и снимки.
- Готовность — `status.readyToUse: true`.
- Восстановление — всегда новый PVC с `dataSource`; существующий том на месте не откатывается.
- Снимок crash-consistent: состояние блоков на момент снимка, как после отключения питания. Для
  application-consistent приложение должно сбросить данные и приостановить запись.
- Снимок живёт в той же системе хранения, что и том. Отказ или удаление системы хранения забирает оба — по
  правилу 3-2-1 это не отдельная копия, пока данные не выгружены наружу (Velero data mover).

## Объектное хранилище

S3-совместимое хранилище выступает в двух ролях: источник правды для пользовательских файлов (изображения товаров,
прайс-листы, документы) и место хранения всех остальных бэкапов. В обеих ролях его нужно защищать от удаления
и перезаписи — репликация внутри хранилища от этого не спасает. Общие свойства объектных хранилищ — в
[object-storage](../../storage/object-storage/index.md).

### Версионирование

С версионированием перезапись создаёт новую версию, а `DELETE` без идентификатора версии — delete marker; прежние
версии остаются.

```bash
aws s3api put-bucket-versioning --bucket shop-uploads --versioning-configuration Status=Enabled
aws s3api list-object-versions --bucket shop-uploads --prefix products/184467.jpg
aws s3api get-object --bucket shop-uploads --key products/184467.jpg --version-id <id> restored.jpg
aws s3api delete-object --bucket shop-uploads --key products/184467.jpg --version-id <id-delete-marker>
```

Последняя команда удаляет delete marker — объект «возвращается». Версионирование без lifecycle растит бакет
бесконечно, поэтому неактуальные версии удаляют по сроку:

```json
{
  "Rules": [
    {
      "ID": "expire-noncurrent",
      "Status": "Enabled",
      "Filter": {},
      "NoncurrentVersionExpiration": {"NoncurrentDays": 30},
      "Expiration": {"ExpiredObjectDeleteMarker": true},
      "AbortIncompleteMultipartUpload": {"DaysAfterInitiation": 7}
    }
  ]
}
```

`NoncurrentDays` — это окно восстановления для объектов: столько времени есть на обнаружение ошибочного удаления.
Версионирование защищает от ошибки приложения и оператора, но не от злоумышленника с правом
`s3:DeleteObjectVersion` — он удалит версии напрямую.

### Object Lock

Object Lock запрещает удалять и перезаписывать версию объекта до заданной даты (модель WORM). Работает только
в бакете с версионированием и относится к конкретной версии.

| | Governance | Compliance |
|---|---|---|
| Кто может снять или сократить | пользователь с `s3:BypassGovernanceRetention` и заголовком `x-amz-bypass-governance-retention:true` | никто, включая root-пользователя аккаунта |
| Продлить срок | можно | можно |
| Назначение | защита от ошибок и от большинства учётных записей | защита от компрометации администратора, требования регуляторов |
| Риск | обход при утечке привилегированных ключей | ошибка в сроке не исправляется; платить за хранение придётся до конца срока |

```bash
aws s3api put-object-lock-configuration --bucket shop-pg-backup --object-lock-configuration \
  '{"ObjectLockEnabled":"Enabled","Rule":{"DefaultRetention":{"Mode":"GOVERNANCE","Days":14}}}'
aws s3api get-object-retention --bucket shop-pg-backup --key <ключ> --version-id <id>
```

- Срок по умолчанию на бакете применяется к каждой новой версии; legal hold — блокировка без срока, снимается
  явно.
- Удаление с идентификатором заблокированной версии даёт `403`; удаление без идентификатора проходит и ставит
  delete marker — данные при этом целы.
- Lock не мешает записывать новые версии: «перезаписанный» бэкап остаётся доступен как предыдущая версия.
- Срок блокировки должен быть не больше срока хранения в инструменте бэкапа, иначе его `expire` будет падать
  на удалении; и не меньше времени, за которое компрометация будет обнаружена.
- Реализация в S3-совместимых хранилищах (MinIO, Ceph RGW, облака) различается: наличие обоих режимов
  и поведение при удалении проверяют на стенде, а не по таблице совместимости.

### Копия самого бакета

Версионирование и lock живут в том же хранилище и том же аккаунте. Потеря аккаунта, площадки или ошибка
провайдера забирает всё, поэтому для данных-источника правды нужна вторая копия:

- репликация бакета в другой регион или аккаунт (в AWS — S3 Replication; по умолчанию delete marker не
  реплицируется, то есть удаление в источнике не удаляет копию);
- для S3-совместимых хранилищ без встроенной репликации — периодическая синхронизация (`rclone sync`,
  `mc mirror`) в бакет другого провайдера, с версионированием на приёмнике: синхронизация без версий добросовестно
  повторит и удаление;
- учётные данные приёмника не дают права удалять версии и недоступны из основного контура.

## Сценарии отказов

| Симптом | Причина | Что делать |
|---|---|---|
| после восстановления etcd в кластере работают «лишние» поды, а PVC в состоянии Lost | состояние откатилось, реальность — нет | сверка узлов и системы хранения с API, ручная чистка и импорт томов |
| после restore etcd контроллеры ведут себя непредсказуемо | не сдвинута ревизия, компоненты работают по старому кэшу | `--bump-revision --mark-compacted`, перезапуск компонентов control plane и kubelet |
| новый кластер из git не поднимается | секреты и ключ шифрования были только в старом кластере | хранить ключи вне кластера; проверять развёртывание с нуля |
| `velero restore` завершился, изменений нет | объекты уже существуют и пропущены | восстанавливать в чистый namespace либо `--existing-resource-policy=update` |
| Velero-бэкап `PartiallyFailed` | не снялся снапшот тома, таймаут data mover | `velero backup describe --details`, логи node-agent |
| restore падает на неизвестном API | бэкап снят до обновления Kubernetes | хранить бэкапы не дольше одного цикла обновления либо восстанавливать в кластер старой версии |
| снапшоты исчезли вместе с namespace | `deletionPolicy: Delete` | `Retain` в классе для бэкапов |
| бакет вырос в разы | версионирование без lifecycle; незавершённые multipart-загрузки | правила `NoncurrentVersionExpiration` и `AbortIncompleteMultipartUpload` |
| инструмент бэкапа не может удалить старые копии | срок object lock больше срока хранения | согласовать сроки |

## Чек-лист

- Кластер разворачивается с нуля из git на стенде; известен список того, чего в git нет.
- Секреты восстанавливаются без доступа к погибшему кластеру; ключи шифрования (Sealed Secrets, SOPS,
  `EncryptionConfiguration`) лежат отдельно.
- Для своего control plane: снимки etcd по расписанию, проверка `etcdutl snapshot status`, копия PKI, отработанная
  процедура восстановления.
- Velero снимает объекты и нужные тома с выгрузкой данных в объектное хранилище вне кластера; восстановление
  в другой namespace проверяется регулярно.
- Тома баз данных исключены из схемы «снапшот как бэкап» и покрыты бэкапом самой БД.
- На бакетах с данными и бэкапами включено версионирование с lifecycle; на бакетах с бэкапами — object lock.
- У данных-источника правды в S3 есть копия в другом аккаунте или у другого провайдера.
- Учётные данные приложений не дают права удалять версии объектов.

## Источники

- [etcd 3.6: Disaster recovery](https://etcd.io/docs/v3.6/op-guide/recovery/)
- [Kubernetes: Operating etcd clusters — backing up and restoring](https://kubernetes.io/docs/tasks/administer-cluster/configure-upgrade-etcd/)
- [Kubernetes: Volume Snapshots](https://kubernetes.io/docs/concepts/storage/volume-snapshots/)
- [Velero 1.19: How Velero works](https://velero.io/docs/v1.19/how-velero-works/),
  [Backup reference](https://velero.io/docs/v1.19/backup-reference/),
  [Restore reference](https://velero.io/docs/v1.19/restore-reference/),
  [CSI snapshot data movement](https://velero.io/docs/v1.19/csi-snapshot-data-movement/)
- [Velero releases](https://github.com/vmware-tanzu/velero/releases)
- [Amazon S3: Object Lock](https://docs.aws.amazon.com/AmazonS3/latest/userguide/object-lock.html)
- [Amazon S3: Versioning](https://docs.aws.amazon.com/AmazonS3/latest/userguide/Versioning.html)
