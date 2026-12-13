# Бэкапы Elasticsearch

Snapshot-репозиторий, расписание через SLM и восстановление — применительно к кластеру, где основной индекс
является проекцией PostgreSQL. Как индекс наполняется и сверяется с базой — в
[индексации и синхронизации](../../../databases/nosql/search/elasticsearch/indexing-and-sync/index.md), аварии
кластера — в [эксплуатации](../../../databases/nosql/search/elasticsearch/cluster-and-operations/index.md). Сверено
с документацией Elasticsearch 9.x; запросы на стенде не выполнялись.

## Нужен ли бэкап, если индекс пересобирается из базы

Каталог в Elasticsearch — производные данные: при потере его можно построить заново. Snapshot здесь не средство
от потери данных, а средство сократить RTO. Решение принимается сравнением двух чисел:

| | Полная переналивка из PostgreSQL | Restore из snapshot + досинхронизация |
|---|---|---|
| Время | часы: чтение базы, сборка документов, анализ текста | минуты — десятки минут: копирование сегментов |
| Нагрузка | на PostgreSQL и на сборщик документов | на сеть и диски Elasticsearch |
| Зависимости | рабочая база, рабочий сборщик, актуальный код маппинга | репозиторий и совместимая версия кластера |
| Результат | заведомо согласован с базой | отстаёт на возраст snapshot, нужна досинхронизация |

Если переналивка укладывается в RTO поиска — snapshot каталога не обязателен, но переналивка должна быть
отработанной процедурой с измеренным временем. Если не укладывается — snapshot нужен, и вместе с ним нужен механизм
досинхронизации.

Что бэкапить в любом случае:

| Что | Почему | Чем |
|---|---|---|
| индексы без источника правды: поисковые логи, аналитика запросов, обучающие данные ранжирования | пересобрать не из чего | SLM по расписанию |
| cluster state: index templates, ingest pipelines, ILM-политики, persistent settings, stored scripts | иначе новый кластер придётся настраивать руками | выделенная политика с `include_global_state` либо те же объекты в git |
| feature states: `security` (роли, пользователи, API-ключи), `kibana` (дашборды, saved objects) | системные индексы восстанавливаются только как feature state | та же выделенная политика |
| маппинги, настройки анализаторов, синонимы | это код: без них не создать индекс под переналивку | git, рядом с кодом сборщика документов |
| конфигурация узлов: `elasticsearch.yml`, keystore, TLS-ключи | в snapshot не входит | git и хранилище секретов |

В snapshot не попадают: transient-настройки, регистрации репозиториев, конфигурационные файлы узлов и файлы
безопасности. Закрытые индексы тоже не снимаются.

## Как устроен snapshot

- Копируются сегменты с primary-шардов. Snapshot инкрементален на уровне сегментов: в репозиторий уходят только
  сегменты, которых там ещё нет. Удаление snapshot убирает только сегменты, не нужные остальным.
- Следствие: частые snapshot дёшевы, а «полного» и «инкрементального» в смысле цепочки нет — любой snapshot
  восстанавливается сам по себе.
- Слияние сегментов (в том числе `_forcemerge`) создаёт новые сегменты, и следующий snapshot копирует их заново.
- Если primary-шард недоступен, snapshot этого индекса не состоится (без `partial: true`).
- Копия каталогов данных узлов бэкапом не является — документация это запрещает прямо.
- В репозитории нельзя ничего менять посторонними средствами.

## Регистрация репозитория

Для S3-совместимого хранилища учётные данные кладут в keystore каждого узла, endpoint — в `elasticsearch.yml`:

```bash
bin/elasticsearch-keystore add s3.client.default.access_key
bin/elasticsearch-keystore add s3.client.default.secret_key
```

```yaml
s3.client.default.endpoint: "https://s3.example.com"
s3.client.default.region: "kz-ala-1"
s3.client.default.path_style_access: true
```

```console
POST _nodes/reload_secure_settings

PUT _snapshot/catalog_backup
{
  "type": "s3",
  "settings": {
    "bucket": "shop-es-snapshots",
    "base_path": "prod",
    "max_snapshot_bytes_per_sec": "100mb"
  }
}

POST _snapshot/catalog_backup/_verify

POST _snapshot/catalog_backup/_analyze?blob_count=100&max_blob_size=100mb
```

| Настройка репозитория | По умолчанию | Смысл |
|---|---|---|
| `bucket` | обязательна | бакет |
| `base_path` | корень бакета | префикс; свой у каждого кластера |
| `readonly` | `false` | только восстановление, запись запрещена |
| `max_snapshot_bytes_per_sec` | `40mb` на узел | ограничение скорости создания |
| `max_restore_bytes_per_sec` | без ограничения | ограничение скорости восстановления |
| `server_side_encryption` | `false` | SSE AES256 |
| `storage_class` | `standard` | класс хранения объектов |

- Тип `s3` требует полной совместимости API с AWS S3. Для MinIO, Ceph RGW и облачных S3-совместимых сервисов
  запускают repository analysis (`_analyze`): если он не проходит или показывает низкую производительность,
  хранилище непригодно; успешный прогон полной совместимости не гарантирует.
- Писать в репозиторий должен один кластер. Второй кластер (стенд для проверки восстановления, DR-площадка)
  регистрирует тот же бакет с `readonly: true`.
- Lifecycle-правила бакета не должны удалять объекты и переводить их в архивные классы вроде Glacier —
  репозиторий перестанет читаться. Срок хранения задаётся только через SLM.
- Про S3 Object Lock в документации репозитория ничего нет, а Elasticsearch сам удаляет и перезаписывает объекты.
  Защиту от удаления строят версионированием бакета с отдельными правами на удаление версий и проверяют на
  стенде, см. [объектное хранилище](../kubernetes-and-object-storage/index.md#объектное-хранилище).
- Регистрация репозитория в snapshot не входит: на новом кластере её выполняют заново, поэтому запрос лежит в git.

## SLM: расписание и хранение

Snapshot lifecycle management создаёт snapshot по расписанию и удаляет старые.

```console
PUT _slm/policy/catalog-hourly
{
  "schedule": "0 5 * * * ?",
  "name": "<catalog-{now/H{yyyy.MM.dd-HH}}>",
  "repository": "catalog_backup",
  "config": {
    "indices": ["products_*", "search_log-*"],
    "include_global_state": false,
    "ignore_unavailable": false,
    "partial": false
  },
  "retention": {
    "expire_after": "3d",
    "min_count": 24,
    "max_count": 100
  }
}

PUT _slm/policy/cluster-state-daily
{
  "schedule": "0 30 2 * * ?",
  "name": "<state-{now/d}>",
  "repository": "catalog_backup",
  "config": {
    "indices": "-*",
    "include_global_state": true
  },
  "retention": {
    "expire_after": "30d",
    "min_count": 7,
    "max_count": 60
  }
}

POST _slm/policy/catalog-hourly/_execute
```

- К имени из `name` SLM дописывает случайный суффикс, поэтому точное имя snapshot для restore берут из списка
  (`GET _snapshot/catalog_backup/catalog-*`).
- `schedule` — cron из шести полей с секундами в первом (`0 5 * * * ?` — на пятой минуте каждого часа) либо
  интервал (`"1h"`).
- `expire_after` — после какого возраста snapshot можно удалять; `min_count` — сколько хранить, даже если истекли;
  `max_count` — сколько хранить максимум, даже если не истекли.
- Удаление выполняет отдельная задача по расписанию `slm.retention_schedule` (по умолчанию `0 30 1 * * ?`, то
  есть раз в сутки в 01:30 UTC) и длится не дольше `slm.retention_duration` (1 час). Немедленно —
  `POST _slm/_execute_retention`.
- Политика удаляет только snapshot, созданные ею самой: сделанные вручную остаются навсегда.
- Cluster state выносят в отдельную политику (`"indices": "-*"`, `include_global_state: true`), а в остальных
  ставят `include_global_state: false`: feature state `security` содержит хеши паролей, и такому snapshot нужен
  более узкий доступ, в идеале — отдельный репозиторий.
- Привилегии: `manage_slm` для управления политиками, `read_slm` для чтения.

Контроль:

```console
GET _slm/policy/catalog-hourly
GET _slm/stats
GET _snapshot/catalog_backup/_current
GET _snapshot/catalog_backup/catalog-*?sort=start_time&order=desc&size=5
GET _health_report/slm
```

В ответе `GET _slm/policy/<id>` есть `last_success`, `last_failure` и `next_execution`: возраст `last_success` —
метрика для алерта. Индикатор `slm` в health API желтеет после `slm.health.failed_snapshot_warn_threshold`
неудачных запусков подряд (по умолчанию 5) — при почасовой политике это пять часов без копии, поэтому собственный
алерт на возраст последнего успешного snapshot надёжнее.

## Восстановление

Открытый индекс восстановить поверх нельзя: существующий индекс должен быть закрыт и иметь то же число primary-
шардов. Для каталога с алиасом удобнее восстановить под другим именем и переключить алиас — тот же приём, что при
смене маппинга.

```console
POST _snapshot/catalog_backup/catalog-2026.12.13-14-pd0qkzrwtkwbfn1lzqmqiq/_restore
{
  "indices": "products_v4",
  "include_global_state": false,
  "rename_pattern": "(.+)",
  "rename_replacement": "$1_restored",
  "index_settings": {
    "index.number_of_replicas": 0
  }
}

GET products_v4_restored/_recovery
GET _cluster/health/products_v4_restored?wait_for_status=yellow&timeout=60s
GET _cat/shards/products_v4_restored?v=true&h=index,shard,prirep,state,node,unassigned.reason
```

Порядок для каталога:

1. Восстановить индекс под новым именем с `number_of_replicas: 0`, дождаться всех primary.
2. Досинхронизировать из PostgreSQL: переотправить в индексацию товары, изменённые с момента начала snapshot
   с запасом (`updated_at >= start_time - 10 минут`), и удалённые за это время. Внешние версии документов делают
   повтор безопасным.
3. Сверить `_count` с числом активных товаров в базе, прогнать эталонные запросы.
4. Вернуть реплики, дождаться зелёного статуса.
5. Переключить алиас одним запросом `_aliases`.

Удаления — слабое место досинхронизации по `updated_at`: товар, удалённый из базы после snapshot, останется
в восстановленном индексе. Нужен либо журнал удалений (outbox, soft delete), либо сверка идентификаторов индекса
с базой после восстановления.

Восстановление в другой кластер: зарегистрировать репозиторий с `readonly: true`, убедиться в запасе места
и в том, что правила размещения шардов (атрибуты узлов) выполнимы на новом кластере.

Восстановление кластера целиком (cluster state и feature states): остановить индексацию и фоновые функции (ILM,
Watcher, ML, мониторинг), удалить существующие индексы и data streams, выполнить restore с `"indices": "*"`
и `"include_global_state": true`, включить функции обратно. При включённой безопасности до восстановления
`security` нужен временный пользователь из файлового realm — без него после удаления системных индексов войти
в кластер будет нечем.

Совместимость версий:

- восстановить snapshot в более старую версию нельзя;
- в 9.x напрямую восстанавливаются индексы, созданные в 8.x и 9.x; созданные в 7.x и раньше — только как archive
  indices или searchable snapshots;
- перед мажорным обновлением делают snapshot, но откат на предыдущую мажорную версию возможен только в отдельный
  кластер старой версии.

## Сценарии отказов

| Симптом | Причина | Что делать |
|---|---|---|
| snapshot в состоянии `PARTIAL` или `FAILED` | недоступен primary-шард, узел ушёл во время копирования | вернуть шард; для индексов без источника правды — разбираться сразу |
| SLM молчит, новых snapshot нет | SLM остановлен (`GET _slm/status`), репозиторий недоступен, истекли ключи | `POST _slm/start`, `_verify` репозитория, обновить keystore и `reload_secure_settings` |
| репозиторий растёт без ограничения | snapshot создавались вручную или другой политикой; retention не успевает | удалить лишнее, увеличить `slm.retention_duration` |
| restore падает: индекс уже существует и открыт | восстановление поверх живого индекса | `rename_pattern` либо закрыть или удалить индекс |
| restore идёт часами | ограничение скорости, мало узлов, реплики создаются одновременно | `number_of_replicas: 0` на время, проверить `max_restore_bytes_per_sec` и `indices.recovery.max_bytes_per_sec` |
| после restore поиск отдаёт устаревшие цены | не выполнена досинхронизация | шаг 2 порядка восстановления |
| репозиторий не читается: `missing blob` | объекты удалены lifecycle-правилом или сторонним процессом | репозиторий потерян частично; вернуть версии объектов, если включено версионирование |
| два кластера пишут в один `base_path` | стенд зарегистрировал прод-репозиторий на запись | `readonly: true` на всех, кроме владельца |

## Чек-лист

- Измерено время полной переналивки каталога и время restore; выбранный путь укладывается в RTO поиска.
- Индексы без источника правды и cluster state покрыты политиками SLM; у политик задан `retention`.
- Репозиторий прошёл `_verify` и `_analyze`; запрос регистрации лежит в git.
- Lifecycle бакета не удаляет объекты и не переводит их в архивные классы.
- Есть алерт на возраст последнего успешного snapshot каждой политики.
- Процедура восстановления включает досинхронизацию из PostgreSQL и обработку удалений.
- Маппинги, анализаторы, синонимы, шаблоны и pipelines лежат в git.
- Восстановление проверяется на отдельном кластере с репозиторием `readonly`.

## Источники

- [Snapshot and restore](https://www.elastic.co/docs/deploy-manage/tools/snapshot-and-restore)
- [Create, monitor and delete snapshots (SLM)](https://www.elastic.co/docs/deploy-manage/tools/snapshot-and-restore/create-snapshots)
- [Restore a snapshot](https://www.elastic.co/docs/deploy-manage/tools/snapshot-and-restore/restore-snapshot)
- [S3 repository](https://www.elastic.co/docs/deploy-manage/tools/snapshot-and-restore/s3-repository)
- [S3 repository settings](https://www.elastic.co/docs/reference/elasticsearch/configuration-reference/s3-repository-settings)
- [Snapshot and restore settings (SLM)](https://www.elastic.co/docs/reference/elasticsearch/configuration-reference/snapshot-restore-settings)
- [Create or update an SLM policy](https://www.elastic.co/docs/api/doc/elasticsearch/operation/operation-slm-put-lifecycle)
