# etcd

Согласованное KV-хранилище на [Raft](../../consensus/raft/index.md). Хранит состояние Kubernetes: каждый под, секрет и
конфигурация лежат здесь.

## Ревизии

У хранилища один общий счётчик, он растёт с каждой записью. Старые значения остаются до сжатия.

Записали цену W712 трижды: 100, 200, 300.

```text
create_revision 2   когда ключ появился
mod_revision    4   когда менялся последний раз
version         3   сколько раз менялся
```

На этом построено остальное:

```bash
etcdctl get price/W712 --rev=2
etcdctl watch price/W712 --rev=3
```

Первая команда вернёт 100. Вторая отдаст изменения начиная с ревизии 3: 200, 300 и всё новое. Клиент, который отвалился,
продолжает с места остановки и ничего не пропускает.

**Условная запись** — «поменять, если никто не менял»:

```text
mod("price/W712") = "3"

put price/W712 999

get price/W712
```

Ревизия уже 4, ответ `FAILURE` и текущее значение. Так же работает `resourceVersion` в Kubernetes: ошибка
`the object has been modified` — это отказ условной записи.

## Аренда

Ключ с арендой исчезает, если её не продлевают. На аренде и условной записи строят
[выбор лидера](../../leader-election/index.md) и блокировки. Готовая блокировка: `etcdctl lock имя команда`, срок
сессии 10 с.

## Пределы

| Что | Значение |
|---|---|
| Размер запроса | 1,5 МиБ (`--max-request-bytes`) |
| Размер базы | 2 ГиБ (`--quota-backend-bytes`), рекомендуют до 8 ГиБ |
| Автосжатие | выключено; в Kubernetes сжимает API-сервер |

Запись на 1,6 МБ: `etcdserver: request is too large`. Kubernetes ограничивает ConfigMap и Secret ещё строже — 1 МиБ.

При превышении квоты база переходит в режим только для чтения. Порядок выхода:

```bash
etcdctl endpoint status -w table
etcdctl compact <ревизия>
etcdctl defrag
etcdctl alarm disarm
```

- `compact` удаляет старые ревизии. После него `--rev=2` отвечает `required revision has been compacted`.
- Файл уменьшает только `defrag`. На это время узел не отвечает, поэтому узлы обходят по одному, лидера последним.

## Диск

Каждая запись ждёт `fsync` на большинстве узлов. Медленный диск — главная причина внезапной смены лидера.

- `etcd_disk_wal_fsync_duration_seconds`: p99 до 10 мс.
- `etcd_disk_backend_commit_duration_seconds`: p99 до 25 мс.
- `etcd_server_leader_changes_seen_total` растёт без выкатов — смотреть диск, затем CPU.

Нужен SSD, который etcd ни с кем не делит.

## Копии

`etcdctl snapshot save` и восстановление —
[копии Kubernetes](../../../infrastructure/backup-recovery/kubernetes-and-object-storage/index.md).

## Когда не подходит

Не для данных приложения: всё хранилище — единицы гигабайт. Ради одной блокировки отдельный кластер не заводят. А etcd
самого Kubernetes приложениям не отдают: перегрузив его, вы уроните кластер.

## Проверка примеров

etcd 3.7.5, один узел: ревизии, условная запись, сжатие, дефрагментация, предел запроса. Превышение квоты не
воспроизводилось, пороги метрик — из документации, по памяти.

## См. также

- [Consul](../consul/index.md), [ZooKeeper](../zookeeper/index.md),
  [архитектура Kubernetes](../../../infrastructure/containerization/k8s/architecture/index.md).

## Источники

- [etcd: Data model](https://etcd.io/docs/v3.6/learning/data_model/),
  [System limits](https://etcd.io/docs/v3.6/dev-guide/limit/), [Maintenance](https://etcd.io/docs/v3.6/op-guide/maintenance/)
