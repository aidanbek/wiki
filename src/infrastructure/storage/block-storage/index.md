# Block Storage

Том — это диск: локальный или сетевой. На нём создают файловую систему и держат базы.

## Три числа

| | Что ограничивает | Кому важно |
|---|---|---|
| IOPS | число операций в секунду | PostgreSQL, мелкие случайные чтения |
| Пропускная способность | МБ/с | бэкап, полное чтение таблицы |
| Задержка `fsync` | время одной фиксации | каждый `COMMIT` |

Третье число в описании диска не пишут, а база упирается именно в него. Замер на NVMe ноутбука, записи по 8 КБ:

| | p50 | p99 | В секунду |
|---|---|---|---|
| Без `fdatasync` | 0,004 мс | 0,008 мс | 226 889 |
| С `fdatasync` | 0,86 мс | 3,3 мс | 987 |

Первая строка — это запись в память ядра. При отключении питания она пропадёт. Одно соединение не зафиксирует больше
транзакций в секунду, чем диск делает `fsync`: здесь около тысячи. Параллельные соединения PostgreSQL объединяют фиксации.

На своём диске проверяют `pg_test_fsync` или `fio` с `--fdatasync=1`. Замер без `fsync` ничего не говорит о базе.

## Локальный или сетевой

| | Локальный NVMe | Сетевой том |
|---|---|---|
| Задержка | доли миллисекунды | обычно миллисекунда и больше |
| Узел умер | данные потеряны | том подключают к другому узлу |
| Снапшот | своими средствами | встроен |
| Подходит | базе, которая сама реплицируется | базе с одной копией |

В AWS один том `gp3` даёт до 80 000 IOPS, `io2` — до 256 000, но предел есть и у самой машины. Маленькая машина не
разгонит быстрый том.

Том «с запасом скорости» (burst) работает быстро, пока не кончатся кредиты, а потом резко замедляется. Признак: база
тормозит каждый день после пары часов нагрузки.

## Kubernetes

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: fast
provisioner: ebs.csi.aws.com
parameters:
  type: gp3
reclaimPolicy: Retain
allowVolumeExpansion: true
volumeBindingMode: WaitForFirstConsumer
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: postgres-data
spec:
  accessModes: [ReadWriteOncePod]
  storageClassName: fast
  resources:
    requests:
      storage: 100Gi
```

- **PVC** — заявка, **PV** — сам том, **StorageClass** — как его создать. Работу выполняет драйвер CSI.
- `reclaimPolicy: Retain` оставляет том после удаления PVC. По умолчанию `Delete`: удалили PVC — удалили данные.
- `WaitForFirstConsumer` создаёт том там, где запустится под. Иначе том окажется в другой зоне, и под зависнет в `Pending`.
- Увеличить том можно, уменьшить — нет.

| Режим доступа | Кто пишет |
|---|---|
| `ReadWriteOnce` | все поды **одного узла** |
| `ReadWriteOncePod` | один под |
| `ReadWriteMany` | поды на разных узлах, нужен NFS или CephFS |

`ReadWriteOnce` не защищает от двух PostgreSQL на одном узле. Для базы берут `ReadWriteOncePod`.

**Узел пропал.** Том остаётся подключённым к нему, и под на новом узле ждёт отключения минутами. Для базы быстрее
переключиться на реплику с собственным диском.

## Снапшот

Быстрая копия тома на момент времени. База после неё восстанавливается как после сбоя питания, если WAL и данные на одном
томе. Снапшот не заменяет [бэкап](../../backup-recovery/postgresql/index.md): он лежит у того же провайдера и содержит те же
ошибки.

## Проверка примеров

`fdatasync` — ext4 на Micron NVMe, 1000 записей, один прогон. Пределы EBS — документация AWS, декабрь 2026. Манифесты не
применялись. Задержка сетевых томов, burst и отключение тома — по памяти.

## См. также

- [WAL](../../../databases/relational/postgres/wal-and-replication/index.md),
  [StatefulSet](../../containerization/k8s/workloads/index.md).

## Источники

- [Kubernetes: Persistent Volumes](https://kubernetes.io/docs/concepts/storage/persistent-volumes/),
  [Storage Classes](https://kubernetes.io/docs/concepts/storage/storage-classes/)
- [Amazon EBS volume types](https://docs.aws.amazon.com/ebs/latest/userguide/ebs-volume-types.html)
