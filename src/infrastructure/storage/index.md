# Storage

| | [Блочное](block-storage/index.md) | [Файловое](file-systems/index.md) | [Объектное](object-storage/index.md) |
|---|---|---|---|
| Единица | блок диска | файл | объект по ключу |
| Доступ | диск одной машины | путь, в том числе по сети | HTTP |
| Изменить середину | да | да | нет, только заменить целиком |
| Несколько машин сразу | обычно нет | да (NFS, CephFS) | да |
| Для чего | PostgreSQL, RabbitMQ, Elasticsearch | старое ПО с общей папкой | загрузки, картинки, выгрузки, бэкапы |

- Файлы пользователей — в объектное. Диск пода исчезает вместе с подом, а общая сетевая папка ломается по-своему.
- База — на блочное с быстрой фиксацией.
- В PostgreSQL хранят ключ объекта, а не файл: `bytea` раздувает бэкап и WAL.

## Разделы

- [Block Storage](block-storage/index.md) — IOPS, `fsync`, тома Kubernetes.
- [File Systems](file-systems/index.md) — место, inode, надёжная запись, NFS.
- [Object Storage](object-storage/index.md) — S3: подписанные ссылки, загрузка, стоимость.
- [Storage Tiers](storage-tiers/index.md) — классы S3 и когда архив дороже обычного.
- [Blob Storage](blob-storage/index.md) — что так называют.
