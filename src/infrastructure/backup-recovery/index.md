# Backup & Recovery

Резервные копии и возврат сервиса в строй после потери данных. Цель — восстановление за известное время с известной
потерей, а не наличие файлов в бакете: копия, из которой ни разу не восстанавливались, считается непроверенной
гипотезой. Раздел устроен как справочник по стеку: PostgreSQL как источник правды, Elasticsearch как производная
проекция, Redis и RabbitMQ как преимущественно восстановимое состояние, Kubernetes и объектное хранилище.

Версии, с документацией которых сверены подстраницы (декабрь 2026): PostgreSQL 19, pgBackRest 2.60, WAL-G 3.0,
Barman 3.21, CloudNativePG 1.31, Elasticsearch 9.x, RabbitMQ 4.4, etcd 3.6, Velero 1.19. Команды в разделе взяты из
документации и на стенде не выполнялись.

## Подстраницы

- [Стратегии бэкапа](backup-strategies/index.md) — логические и физические копии,
  [full](backup-strategies/full-backup/index.md) / [incremental](backup-strategies/incremental/index.md) /
  [differential](backup-strategies/differential/index.md),
  правило 3-2-1-1-0, неизменяемые копии, шифрование и ключи, сроки хранения (GFS).
- [Point-in-Time Recovery](point-in-time-recovery/index.md) — восстановление на момент времени: из чего складывается,
  чем ограничены окно и RPO.
- [Disaster Recovery](disaster-recovery/index.md) — классы DR-стратегий с ценой, [RTO и RPO](disaster-recovery/rto-rpo/index.md)
  с расчётами, [failover](disaster-recovery/failover/index.md).
- [PostgreSQL](postgresql/index.md) — `pg_dump` против `pg_basebackup`, архив WAL, PITR по шагам, инкрементальные
  копии, pgBackRest / WAL-G / Barman, CloudNativePG, проверка копий.
- [Elasticsearch](elasticsearch/index.md) — snapshot-репозиторий, SLM, restore; что бэкапить, если индекс
  пересобирается из базы.
- [Redis и RabbitMQ](redis-and-rabbitmq/index.md) — что из состояния стоит копировать: RDB-копии, экспорт
  definitions, почему очереди не бэкапят.
- [Kubernetes и объектное хранилище](kubernetes-and-object-storage/index.md) — снимок etcd, Velero, манифесты в git,
  снапшоты PVC, версионирование и object lock в S3.
- [Проверка восстановления](restore-testing/index.md) — уровни проверки, автоматическое тестовое восстановление,
  метрики и алерты, runbook, типичные провалы.

## Что потеряли — чем восстанавливать

| Что случилось | Чем восстанавливать | Где описано |
|---|---|---|
| `DELETE` без `WHERE`, сбойная миграция, баг испортил строки | PITR в отдельный экземпляр на момент до ошибки, перенос данных | [postgresql](postgresql/index.md#pitr-по-шагам) |
| нужна одна таблица или одна база из кластера | `pg_restore -t` из логического дампа либо PITR в стороне и `pg_dump` таблицы | [postgresql](postgresql/index.md#логический-дамп-pg_dump-и-pg_restore) |
| умер primary, реплика жива | failover, а не восстановление из копии | [failover](disaster-recovery/failover/index.md) |
| потеряны все узлы PostgreSQL или том с данными | базовая копия + архив WAL до последнего сегмента | [postgresql](postgresql/index.md) |
| индекс Elasticsearch красный или удалён | restore из snapshot, затем досинхронизация из PostgreSQL; либо полная переналивка | [elasticsearch](elasticsearch/index.md) |
| потерян Redis с очередями и сессиями | поднять пустым или из RDB; задания восстановить из источника правды | [redis-and-rabbitmq](redis-and-rabbitmq/index.md) |
| потерян кластер RabbitMQ | новый кластер + импорт definitions; сообщения переопубликовать из outbox | [redis-and-rabbitmq](redis-and-rabbitmq/index.md#rabbitmq) |
| удалён namespace или объекты Kubernetes | применить манифесты из git, недостающее — из Velero | [kubernetes-and-object-storage](kubernetes-and-object-storage/index.md) |
| потерян control plane | восстановление etcd из снимка либо новый кластер + git + Velero | [kubernetes-and-object-storage](kubernetes-and-object-storage/index.md#etcd) |
| удалены или перезаписаны объекты в S3 | предыдущая версия объекта, снятие delete marker | [kubernetes-and-object-storage](kubernetes-and-object-storage/index.md#объектное-хранилище) |
| скомпрометированы учётные данные, шифровальщик | неизменяемая копия в отдельном аккаунте | [backup-strategies](backup-strategies/index.md#неизменяемые-копии) |
| потеряна площадка целиком | DR-план: копии и инфраструктура на второй площадке | [disaster-recovery](disaster-recovery/index.md) |

## Компонент — способ — RPO и RTO

Числа — порядок величины для типовой настройки, а не обещание: фактические значения (RPA, RTA) получают только
замером на учениях, см. [restore-testing](restore-testing/index.md).

| Компонент | Роль данных | Способ | RPO | RTO |
|---|---|---|---|---|
| PostgreSQL | источник правды | базовая копия раз в сутки + непрерывный архив WAL (pgBackRest, WAL-G, Barman) | до `archive_timeout` (обычно 1 мин); секунды при потоковом приёме WAL | время копирования базы + проигрывание WAL: десятки минут — часы |
| PostgreSQL | то же, отказ узла | реплика + Patroni | секунды (async), 0 для подтверждённых транзакций (sync) | десятки секунд |
| PostgreSQL | логическая ошибка в одной таблице | PITR в стороне либо логический дамп | момент до ошибки либо момент дампа | часы: восстановление + перенос |
| Elasticsearch, каталог | проекция PostgreSQL | snapshot по SLM + досинхронизация из базы; запасной путь — полная переналивка | 0 после досинхронизации | restore: минуты — десятки минут; переналивка: часы |
| Elasticsearch, cluster state | шаблоны, pipelines, роли | выделенный snapshot с `include_global_state` + конфигурация в git | интервал SLM | минуты |
| Redis, кэш | восстановимо | не бэкапится | — | время прогрева |
| Redis, сессии и очереди | состояние с источником правды в базе | AOF + реплика; RDB-копии по расписанию как страховка | секунда (AOF `everysec`) при живом томе; интервал RDB при потере тома | минуты |
| RabbitMQ, топология | конфигурация | definitions в git или экспорт по расписанию | последний экспорт | минуты |
| RabbitMQ, сообщения | транзитные данные | не бэкапятся; quorum-очереди + outbox на стороне издателя | 0 при потере меньшинства узлов | переопубликация из outbox |
| Kubernetes, объекты | конфигурация | git (GitOps) + Velero по расписанию; etcd snapshot для своего control plane | последний коммит / интервал Velero | десятки минут — часы |
| Тома (PVC) | зависит от приложения | CSI-снапшот с выгрузкой в объектное хранилище | интервал снапшота | минуты — часы |
| S3, пользовательские файлы | источник правды | версионирование + репликация в другой бакет или аккаунт | секунды — минуты (лаг репликации) | минуты на объект; часы на бакет |

## Что определяет схему

- Источник правды копируется с PITR, производные данные — только если пересборка дольше допустимого RTO.
- Репликация и бэкап решают разные задачи: реплика спасает от отказа узла и мгновенно повторяет ошибочный `DELETE`,
  бэкап спасает от ошибки и порчи данных, но восстанавливается долго. Нужны оба.
- Копии лежат вне того, что они защищают: другой аккаунт или провайдер, отдельные учётные данные, запрет удаления.
- Восстановление — согласованная процедура для нескольких хранилищ: PostgreSQL восстанавливается на момент T, после
  чего Elasticsearch, Redis и очереди приводятся к базе, а не наоборот.
- Копия содержит те же персональные данные, что и прод: шифрование, контроль доступа и сроки хранения обязательны.

## Источники

- [PostgreSQL: Backup and Restore](https://www.postgresql.org/docs/current/backup.html)
- [Elasticsearch: Snapshot and restore](https://www.elastic.co/docs/deploy-manage/tools/snapshot-and-restore)
- [RabbitMQ: Backup and Restore](https://www.rabbitmq.com/docs/backup)
- [Redis persistence](https://redis.io/docs/latest/operate/oss_and_stack/management/persistence/)
- [etcd: Disaster recovery](https://etcd.io/docs/v3.6/op-guide/recovery/)
- [Velero documentation](https://velero.io/docs/v1.19/)
- [AWS: Disaster recovery options in the cloud](https://docs.aws.amazon.com/whitepapers/latest/disaster-recovery-workloads-on-aws/disaster-recovery-options-in-the-cloud.html)
