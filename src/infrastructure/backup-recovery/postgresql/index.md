# Бэкапы PostgreSQL

Чем копировать PostgreSQL, как восстановить на момент времени и как убедиться, что копия рабочая. Устройство WAL,
слоты, репликация и Patroni — в [WAL и репликация](../../../databases/relational/postgres/wal-and-replication/index.md);
здесь — только копии и восстановление. Параметры и ключи сверены с документацией PostgreSQL 19 (вышла 19 ноября
2026), pgBackRest 2.60.1, WAL-G 3.0.10, Barman 3.21.0, CloudNativePG 1.31.0. Команды на стенде не выполнялись.

## Логическая и физическая копия

| | Логическая (`pg_dump`) | Физическая (`pg_basebackup`, pgBackRest, WAL-G, Barman) |
|---|---|---|
| Что копируется | SQL-описание объектов и данные одной базы | файлы кластера целиком, все базы |
| Гранулярность восстановления | база, схема, таблица | только кластер целиком |
| PITR | нет: состояние на момент начала дампа | да, вместе с архивом WAL |
| Между мажорными версиями и архитектурами | да | нет: та же мажорная версия и платформа |
| Индексы | пересоздаются при восстановлении | копируются как есть |
| Скорость восстановления больших баз | медленно: `COPY` + построение индексов | скорость копирования файлов + проигрывание WAL |
| Bloat и порча страниц | не переносятся; дамп читает все строки и падает на битой странице | переносятся как есть |
| Роли и tablespaces | отдельно, `pg_dumpall -g` | внутри копии |

Практический вывод: основная схема — физическая копия с архивом WAL; логический дамп — дополнение для переноса
между версиями, выборочного восстановления таблицы и как независимый от формата файлов второй вид копии.

## Логический дамп: `pg_dump` и `pg_restore`

`pg_dump` работает в одной транзакции со снимком: копия согласована, писателей и читателей не блокирует, на объекты
берёт `ACCESS SHARE`. Этот режим конфликтует с DDL: `ALTER TABLE` встанет в очередь за дампом, а за ним — все
остальные запросы к таблице (см. [блокировки](../../../databases/relational/postgres/locks/index.md)). Долгий дамп
держит горизонт xmin и мешает [vacuum](../../../databases/relational/postgres/vacuum/index.md), поэтому на больших
базах его снимают с реплики.

```bash
pg_dump -h replica -U backup -d shop -Fd -j 8 -Z zstd:level=6 --lock-wait-timeout=30s -f /backup/shop.dir
pg_dumpall -h primary -U postgres --globals-only -f /backup/globals.sql
```

| Формат `-F` | Параллельный дамп `-j` | Параллельное восстановление | Сжатие | Выборочное восстановление |
|---|---|---|---|---|
| `p` (plain SQL) | нет | нет, через `psql` | по умолчанию нет | нет |
| `c` (custom) | нет | да | gzip по умолчанию | да |
| `d` (directory) | да | да | gzip по умолчанию | да |
| `t` (tar) | нет | нет | нет | да |

- `pg_dump` копирует одну базу; роли и tablespaces — только `pg_dumpall --globals-only` (`--no-role-passwords`, если
  хеши паролей не должны попасть в файл). Вывод `pg_dumpall` — всегда SQL-скрипт для `psql`.
- С реплики не попадают данные unlogged-таблиц.
- Статистика планировщика по умолчанию не выгружается (`--no-statistics`); с `--statistics` она попадёт в дамп, но
  документация всё равно советует `ANALYZE` после восстановления.
- `pg_dump` новее сервера работает (серверы начиная с 9.2), старее — отказывается. Дамп грузят той же или более
  новой версией; для обновления мажорной версии дамп снимают утилитами новой версии.
- В PostgreSQL 19 `standard_conforming_strings` всегда `on`: дамп, снятый `pg_dump` до 19 при `off`, в 19 не
  загрузится корректно.

Восстановление:

```bash
psql -X -h target -U postgres -f /backup/globals.sql postgres
pg_restore -h target -U postgres -d postgres --create -j 8 --exit-on-error /backup/shop.dir
pg_restore -l /backup/shop.dir > shop.list
pg_restore -h target -U postgres -d shop_restore -L shop.list -j 4 /backup/shop.dir
pg_restore -h target -U postgres -d shop_restore -t orders --data-only /backup/shop.dir
```

- `-j` работает только с форматами `c` и `d` и несовместим с `--single-transaction`.
- `--create` создаёт базу с именем из архива; база из `-d` нужна только для подключения.
- `--clean --if-exists` удаляет объекты перед созданием; `--no-owner --no-privileges` — для восстановления под
  другим владельцем.
- `-l` выводит оглавление архива, `-L` восстанавливает только перечисленное в отредактированном списке.
- По умолчанию `pg_restore` продолжает после ошибок и печатает их число в конце; в автоматике нужен
  `--exit-on-error`.
- Восстановление выполняет произвольный SQL из дампа с правами подключившегося пользователя: чужой дамп сначала
  смотрят глазами (`pg_restore -f script.sql dump`).

Чего у дампа нет: RPO равен интервалу между дампами, а время восстановления растёт быстрее объёма — индексы и
внешние ключи строятся заново.

## Физическая копия: `pg_basebackup`

Копирует весь кластер по протоколу репликации, пока сервер работает. Нужны роль с `REPLICATION`, запись
`replication` в `pg_hba.conf` и свободные `max_wal_senders` (один на копию, второй на поток WAL).

```bash
pg_basebackup -h replica -U replicator -D /backup/base/2026-12-13 -Ft -X stream -c fast \
  -Z server-zstd:level=3 --manifest-checksums=SHA256 -P
```

| Ключ | Смысл |
|---|---|
| `-Fp` / `-Ft` | каталог как `PGDATA` (по умолчанию) либо `base.tar` + по файлу на tablespace |
| `-X stream` | по умолчанию; WAL за время копирования идёт вторым соединением, копия самодостаточна |
| `-X fetch`, `-X none` | WAL забирается в конце либо не включается (тогда нужен архив) |
| `-c fast` | немедленный checkpoint; по умолчанию `spread` — ждать размазанного |
| `-Z [client\|server]-метод[:уровень]` | `gzip`, `lz4`, `zstd`; сжатие на сервере экономит сеть |
| `-i manifest` | инкрементальная копия относительно копии с этим манифестом (сервер 17+) |
| `-R`, `-S`, `-C` | подготовить реплику, использовать и создать слот |
| `--manifest-checksums` | алгоритм контрольных сумм файлов в `backup_manifest`, по умолчанию `CRC32C` |
| `-r` | ограничение скорости, от 32 kB/s |

Сама по себе такая копия даёт состояние только на момент её окончания. Сама она не знает ни про расписание, ни про
хранение, ни про удаление старого архива — поэтому в проде её оборачивают инструментом из раздела ниже.

Снапшот тома (LVM, облачный диск, CSI) допустим как физическая копия, только если он атомарен для всех томов
кластера сразу (данные, `pg_wal`, tablespaces): при старте PostgreSQL выполнит crash recovery. Снапшоты нескольких
томов в разные моменты дают несогласованную копию; тогда нужен низкоуровневый API —
`pg_backup_start(label, fast)` и `pg_backup_stop()` в одном соединении, с сохранением возвращённого `backup_label`.

## Архив WAL

Базовая копия плюс непрерывная цепочка WAL от неё — это и есть возможность PITR. Архивирование включается на
primary:

```ini
wal_level = replica
archive_mode = on
archive_command = 'pgbackrest --stanza=shop archive-push %p'
archive_timeout = 60
```

| Параметр | По умолчанию | Смысл | Применение |
|---|---|---|---|
| `archive_mode` | `off` | `on` — архивирует primary; `always` — ещё и реплика во время восстановления | рестарт |
| `archive_command` | пусто | shell-команда на каждый завершённый сегмент; `%p` — путь, `%f` — имя файла | reload |
| `archive_library` | пусто | модуль архивации вместо команды; задать оба нельзя | reload |
| `archive_timeout` | `0` | принудительно переключать сегмент не реже, чем раз в N секунд | reload |
| `summarize_wal` | `off` | вести сводки WAL для инкрементальных копий | reload |
| `wal_summary_keep_time` | `10d` | срок хранения сводок | reload |

Требования к `archive_command` из документации:

- код возврата 0 — тогда и только тогда, когда файл надёжно сохранён; после нуля сервер удаляет или
  переиспользует сегмент;
- существующий файл в архиве не перезаписывается; если содержимое совпадает — 0, если отличается — ошибка;
- при ненулевом коде сервер повторяет попытку бесконечно, а сегменты копятся в `pg_wal`.

Последний пункт — главный операционный риск: сломанная архивация (истёк ключ S3, кончилось место в репозитории)
сначала незаметна, потом заполняет диск primary и останавливает его. Проверка:

```sql
SELECT archived_count, last_archived_wal, last_archived_time,
       failed_count, last_failed_wal, last_failed_time,
       now() - last_archived_time AS since_last_archive
FROM pg_stat_archiver;
```

`archive_timeout` ограничивает RPO сверху: сегмент уходит в архив, когда заполнен (16 MB) или по таймауту.
Принудительно переключённый сегмент занимает в архиве столько же, сколько полный (до сжатия), поэтому значения
меньше минуты раздувают архив; документация называет разумным порядок минуты. Если RPO в минуту много, WAL
принимают потоком: `pg_receivewal` со слотом (так работает `barman receive-wal`) пишет журнал по мере появления,
потеря — секунды; с `--synchronous` и записью приёмника в `synchronous_standby_names` — ноль для подтверждённых
транзакций ценой задержки `COMMIT`. Слот приёмника нужно мониторить так же, как слот реплики: остановившийся
приёмник копит WAL на primary.

## PITR по шагам

Сценарий: в 14:32:10 выполнен ошибочный `UPDATE` без условия. Цель — состояние на 14:32:00.

Правило первое: не восстанавливать поверх прода. Копию поднимают на отдельном экземпляре, проверяют, затем либо
переносят из неё нужные строки (`pg_dump -t` → `pg_restore`, `postgres_fdw`), либо переключают приложение на неё.
Так сохраняется всё, что записано после ошибки, и остаётся возможность повторить попытку с другой точкой.

Шаги по документации, для копии, снятой `pg_basebackup -Ft`:

1. Подготовить пустой каталог данных той же мажорной версии; владелец — пользователь СУБД, права `0700`.
2. Выбрать базовую копию, законченную **до** целевого момента: восстановиться можно только на точку после окончания
   копии.
3. Развернуть копию; при инкрементальных — сначала собрать полную через `pg_combinebackup`.
4. Очистить `pg_wal/` от содержимого копии. Если восстанавливается сам упавший сервер — положить туда сегменты,
   которые не успели уйти в архив: без них потеряется хвост после последнего архивированного сегмента.
5. Задать параметры восстановления и создать `recovery.signal`.
6. Закрыть доступ приложениям (`pg_hba.conf` или отдельный порт) и запустить сервер.
7. Проверить данные, затем завершить восстановление.

```bash
install -d -o postgres -g postgres -m 0700 /var/lib/postgresql/19/restore
tar -xf /backup/base/2026-12-13/base.tar.zst -C /var/lib/postgresql/19/restore
rm -rf /var/lib/postgresql/19/restore/pg_wal/*
touch /var/lib/postgresql/19/restore/recovery.signal
```

```ini
restore_command = 'cp /mnt/wal-archive/%f %p'
recovery_target_time = '2026-12-13 14:32:00+05'
recovery_target_inclusive = off
recovery_target_timeline = 'latest'
recovery_target_action = 'pause'
port = 5433
```

| Параметр | Значения | Смысл |
|---|---|---|
| `restore_command` | shell-команда | достаёт сегмент из архива; обязана вернуть не ноль, если файла нет — это штатная ситуация |
| `recovery_target_time` | timestamp с зоной | остановиться на этом моменте |
| `recovery_target_lsn`, `recovery_target_xid` | LSN, xid | остановиться на позиции журнала или транзакции |
| `recovery_target_name` | имя | точка, созданная `pg_create_restore_point()` |
| `recovery_target = 'immediate'` | | остановиться, как только копия стала согласованной |
| `recovery_target_inclusive` | `on` / `off` | остановиться сразу после цели либо перед ней |
| `recovery_target_timeline` | `latest` / `current` / номер | по какой линии времени идти |
| `recovery_target_action` | `pause` / `promote` / `shutdown` | что делать по достижении цели |

Задать можно только одну цель из `time`, `lsn`, `xid`, `name`, `immediate`. Время всегда пишут с часовым поясом:
без него значение трактуется в зоне сервера, и ошибка на несколько часов выясняется только после проверки данных.

При `pause` сервер останавливает проигрывание и принимает запросы на чтение. Дальше два пути:

```sql
SELECT pg_is_in_recovery(), pg_last_xact_replay_timestamp();
SELECT count(*) FROM orders WHERE status = 'paid';
SELECT pg_wal_replay_resume();
```

- данные верные — `pg_wal_replay_resume()` завершает восстановление, сервер переходит на новую линию времени
  и открывается на запись;
- остановились рано — выключить сервер, сдвинуть цель позже, запустить снова; остановились поздно — развернуть
  копию заново: назад WAL не проигрывается.

Перед рискованной операцией (миграция данных, массовый пересчёт) именованную точку создают заранее:
`SELECT pg_create_restore_point('before_price_recalc')` — и цель задают по имени, а не подбирают время по логам.

**Линии времени.** Завершённое восстановление создаёт новую timeline: её номер — первые восемь цифр имени сегмента
(`00000002…`), рядом в архиве появляется файл `00000002.history`. Это позволяет после неудачного PITR
восстановиться ещё раз — в том числе на момент исходной линии после точки первого восстановления. По умолчанию
`recovery_target_timeline = latest`, то есть восстановление пойдёт по самой новой ветке; чтобы вернуться на
исходную, указывают её номер или `current`. Восстановиться на линию, ответвившуюся раньше базовой копии, нельзя.

**Сколько это займёт.** Время PITR = развёртывание базовой копии + проигрывание WAL от конца копии до цели
+ проверка. Проигрывание идёт в один процесс, и его скорость заранее неизвестна — её измеряют на учениях.
Чем реже базовые копии, тем больше WAL проигрывать: при суточной копии худший случай — 24 часа журнала. Расчёт
на примере — в [RTO и RPO](../disaster-recovery/rto-rpo/index.md).

## Инкрементальные копии (PostgreSQL 17+)

С версии 17 сервер умеет отдавать только изменившиеся блоки. Для этого процесс WAL summarizer пишет сводки
изменённых блоков в `pg_wal/summaries`:

```ini
summarize_wal = on
wal_summary_keep_time = '10d'
```

```bash
pg_basebackup -h primary -U replicator -D /backup/full -c fast
pg_basebackup -h primary -U replicator -D /backup/incr1 -c fast -i /backup/full/backup_manifest
pg_basebackup -h primary -U replicator -D /backup/incr2 -c fast -i /backup/incr1/backup_manifest
pg_combinebackup -o /var/lib/postgresql/19/restore /backup/full /backup/incr1 /backup/incr2
```

- Инкрементальную копию нельзя запустить напрямую: `pg_combinebackup` собирает из цепочки синтетическую полную,
  аргументы — от полной к последней.
- Сводки должны покрывать весь интервал от опорной копии. Если `summarize_wal` был выключен или сводки старше
  `wal_summary_keep_time` удалены, копия завершится ошибкой: интервал между копиями должен быть заметно меньше
  срока хранения сводок.
- Сервер не отслеживает, какие копии от каких зависят; удалили звено — потеряли всё после него. Учёт цепочек —
  задача внешнего инструмента (Barman умеет: `barman backup --incremental <id>` при `backup_method = postgres`).
- `pg_combinebackup` проверяет связность цепочки, но не целостность копий — для этого `pg_verifybackup`. Контрольные
  суммы страниц он не пересчитывает: после включения или выключения checksums нужна новая полная копия.
- `--link`, `--clone`, `--copy-file-range` ускоряют сборку на одной файловой системе.
- На реплике инкрементальная копия может не сняться, если с прошлой копии не появилось новой restartpoint.
- В 19 в `pg_stat_progress_basebackup` появилась колонка `backup_type` (`full` / `incremental`).

pgBackRest и WAL-G используют собственные механизмы инкрементальности (блочные дельты, сравнение LSN страниц)
и от `summarize_wal` не зависят.

## Копия с реплики

Снимать копию с реплики — обычная практика: primary не тратит ввод-вывод. Ограничения из документации:

- на primary должен быть включён `full_page_writes`;
- если реплику повысили во время копирования, копия не состоится;
- реплика не может сама переключить сегмент WAL: при слабой записи копия ждёт последний сегмент, помогает
  `pg_switch_wal()` на primary;
- архивировать WAL с реплики можно только при `archive_mode = always`; обычно архив продолжает вести primary;
- логический дамп с реплики упирается в конфликты восстановления: долгий запрос отменяется, если не увеличить
  `max_standby_streaming_delay` или не включить `hot_standby_feedback` (цена второго — bloat на primary).

Копия с реплики наследует её состояние. Если реплика отстала на сутки или остановилась, копия будет формально
успешной и бесполезной — отставание реплики, с которой снимают копии, проверяют перед запуском.

## Инструменты: pgBackRest, WAL-G, Barman

Все три решают то, чего нет в `pg_basebackup`: каталог копий, архив WAL с параллельной отправкой, хранение
в объектном хранилище, политика удаления, проверка, восстановление одной командой.

| | pgBackRest 2.60 | WAL-G 3.0 | Barman 3.21 |
|---|---|---|---|
| Язык, форма | C, один бинарник, агент на каждом узле БД | Go, один бинарник, настраивается переменными окружения | Python, обычно отдельный backup-сервер |
| Хранилища | POSIX, S3, GCS, Azure, SFTP; несколько репозиториев сразу | S3, GCS, Azure, файловая система и другие | диск backup-сервера; S3/GCS/Azure через `barman-cloud-*` |
| Типы копий | full, differential, incremental; блочные дельты (`repo-block`) | full и delta (сравнение LSN страниц), длина цепочки — `WALG_DELTA_MAX_STEPS` | rsync с дедупликацией хардлинками либо `pg_basebackup`; блочные инкременты — нативные PG 17+ |
| Приём WAL | `archive_command`, асинхронно и параллельно | `archive_command` либо демон | `archive_command` и потоковый `pg_receivewal` со слотом |
| Шифрование на клиенте | AES-256-CBC (`repo-cipher-type`) | libsodium, OpenPGP | серверное шифрование хранилища (SSE, SSE-C) в `barman-cloud-*` |
| Проверка | `check`, `verify`, контрольные суммы страниц при копировании | `wal-verify`, `backup-push --verify` | `check`, `check-backup`, `verify-backup` (обёртка `pg_verifybackup`) |
| Копия с реплики | `backup-standby` | запуск `backup-push` на реплике | да, при потоковой схеме |
| Другие СУБД | нет | MySQL, MongoDB, Redis и другие | нет |

Критерии выбора:

- **pgBackRest** — вариант по умолчанию для PostgreSQL на ВМ и под Patroni: дельта-восстановление (`--delta`
  перезаписывает только отличающиеся файлы), блочные инкременты, несколько репозиториев с разным хранением,
  самая подробная документация. Статус проекта: 27 апреля 2026 автор объявил об архивации репозитория после
  потери спонсора; в мае сопровождение возобновлено на деньги коалиции спонсоров (в README перечислены AWS,
  Supabase, pgEdge, Tiger Data, Percona и другие), релизы выходят: 2.60.0 — 18 октября, 2.60.1 — 16 ноября 2026,
  PostgreSQL 19 поддерживается. Риск одного сопровождающего остался, критичных причин уходить нет.
- **WAL-G** — когда нужен один инструмент на несколько СУБД или минимальная обвязка в контейнере: вся
  конфигурация в переменных окружения. Документация беднее, матрицы поддерживаемых версий PostgreSQL нет —
  в заметках к 3.0.10 сказано лишь, что интеграционные тесты идут на версиях 10 и 14–18. Совместимость с 19 нужно
  проверить самому до обновления.
- **Barman** — когда нужен выделенный backup-сервер с потоковым приёмом WAL (RPO в секунды без `archive_timeout`)
  и когда копии строятся на нативных инкрементах PostgreSQL. `barman-cloud-*` лежит в основе бэкапов
  CloudNativePG.
- В Kubernetes под оператором инструмент выбирает оператор: CloudNativePG — Barman Cloud, Zalando — WAL-G,
  Crunchy PGO — pgBackRest.

### pgBackRest: минимальная рабочая схема

```ini
[global]
repo1-type=s3
repo1-s3-endpoint=s3.example.com
repo1-s3-bucket=shop-pg-backup
repo1-s3-region=kz-ala-1
repo1-path=/pgbackrest
repo1-retention-full=2
repo1-retention-diff=6
repo1-cipher-type=aes-256-cbc
repo1-bundle=y
repo1-block=y
process-max=4
start-fast=y
archive-async=y
spool-path=/var/spool/pgbackrest
compress-type=zst

[global:archive-push]
process-max=2

[global:archive-get]
process-max=2

[shop]
pg1-path=/var/lib/postgresql/19/main
```

Ключи доступа к S3 (`repo1-s3-key`, `repo1-s3-key-secret`) и парольную фразу (`repo1-cipher-pass`) в файл не
кладут — их передают переменными окружения `PGBACKREST_REPO1_S3_KEY`, `PGBACKREST_REPO1_S3_KEY_SECRET`,
`PGBACKREST_REPO1_CIPHER_PASS` из секрета.

```bash
pgbackrest --stanza=shop stanza-create
pgbackrest --stanza=shop check
pgbackrest --stanza=shop --type=full backup
pgbackrest --stanza=shop --type=diff backup
pgbackrest --stanza=shop --type=incr backup
pgbackrest --stanza=shop info
pgbackrest --stanza=shop verify
pgbackrest --stanza=shop expire
```

- `check` проверяет всю цепочку: принудительно переключает сегмент WAL и ждёт его в репозитории. Это первая
  команда после настройки и хороший периодический тест архивации.
- `repo1-retention-full=2` хранит две полные копии и весь WAL, нужный для PITR от старшей из них; срок вместо
  количества задаёт `repo1-retention-full-type=time`. Устаревшее удаляется после успешной копии или командой
  `expire`.
- `repo1-block=y` (требует `repo1-bundle=y`) хранит в diff/incr только изменившиеся части файлов.
- `archive-async=y` отправляет WAL пачками через `spool-path` — без этого на записи в сотни сегментов в минуту
  архивация отстаёт.
- Копия с реплики: `pg2-host`/`pg2-path` для реплики и `backup-standby=y`; соединение с primary всё равно нужно.

PITR средствами pgBackRest — те же шаги, что выше, одной командой: она сама выберет копию, пропишет
`restore_command` и цель.

```bash
systemctl stop postgresql
pgbackrest --stanza=shop --delta --type=time "--target=2026-12-13 14:32:00+05" --target-action=pause \
  --pg1-path=/var/lib/postgresql/19/restore restore
```

Параметры `archive-push-queue-max` и `backup-standby=prefer` существуют, но здесь не описаны: по документации
2.60 их поведение не сверялось.

### WAL-G: минимальная рабочая схема

```bash
export WALG_S3_PREFIX=s3://shop-pg-backup/walg
export AWS_ENDPOINT=https://s3.example.com
export AWS_S3_FORCE_PATH_STYLE=true
export AWS_REGION=kz-ala-1
export WALG_COMPRESSION_METHOD=zstd
export WALG_DELTA_MAX_STEPS=6
export WALG_LIBSODIUM_KEY_PATH=/etc/wal-g/key
export PGHOST=/var/run/postgresql
```

```ini
archive_command = 'wal-g wal-push %p'
restore_command = 'wal-g wal-fetch %f %p'
```

```bash
wal-g backup-push /var/lib/postgresql/19/main
wal-g backup-list --pretty --detail
wal-g wal-verify integrity timeline
wal-g delete retain FULL 2 --confirm
wal-g backup-fetch /var/lib/postgresql/19/restore LATEST
```

- `WALG_DELTA_MAX_STEPS` по умолчанию 0 — дельта-копии выключены; значение задаёт максимальную длину цепочки до
  следующей полной. `WALG_DELTA_ORIGIN=LATEST_FULL` делает дельты дифференциальными.
- `delete` без `--confirm` — сухой прогон. В бакете с версионированием `delete --confirm` удаляет все версии
  и delete markers, то есть обходит защиту версионированием; против этого помогает только object lock.
- `wal-verify integrity` ищет пропуски в архиве WAL, `timeline` — расхождение линий времени (признак split-brain).
- `wal-fetch` возвращает код 74, если сегмента в хранилище нет.
- Сжатие по умолчанию — `lz4`.

### Barman: что отличается

Barman работает с выделенного сервера и описывает каждый экземпляр секцией конфигурации. Метод копирования —
`backup_method = rsync` (через SSH и низкоуровневый API), `postgres` (`pg_basebackup`) или `snapshot`; WAL
приходит через `archive_command` с `barman-wal-archive` и/или потоком (`streaming_archiver = on`,
`create_slot = auto`).

```bash
barman check shop
barman backup --wait shop
barman backup --incremental latest shop
barman list-backups shop
barman verify-backup shop latest
barman restore --target-time "2026-12-13 14:32:00+05:00" --target-action pause \
  --remote-ssh-command "ssh postgres@pg-restore" shop latest /var/lib/postgresql/19/restore
```

`barman recover` переименован в `barman restore` (старое имя объявлено устаревшим). `barman keep` выводит копию
из-под политики удаления. Barman 3.20+ требует Python 3.12.

## CloudNativePG и операторы

В Kubernetes копии описываются ресурсами оператора. CloudNativePG 1.31 (10 декабря 2026; PostgreSQL 19 — образ по
умолчанию) даёт два способа:

- объектное хранилище через Barman Cloud Plugin (`plugin-barman-cloud`, 0.16.0): базовые копии и архив WAL
  в S3-совместимом бакете, политика хранения, PITR;
- снапшоты томов через CSI: быстрее на больших базах, политику хранения оператор не ведёт, для PITR всё равно
  нужен архив WAL.

Встроенный `barmanObjectStore` объявлен устаревшим в 1.26 и удаляется в 1.32: 1.31 — последняя минорная версия
с ним, мигрировать на плагин нужно до обновления. `spec.backup.retentionPolicy` тоже устарел — хранением
управляет плагин.

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: ScheduledBackup
metadata:
  name: shop-daily
spec:
  schedule: "0 0 2 * * *"
  backupOwnerReference: self
  cluster:
    name: shop
  method: plugin
  pluginConfiguration:
    name: barman-cloud.cloudnative-pg.io
```

- В `schedule` шесть полей, первое — секунды: `0 0 2 * * *` — в 02:00, а не «каждые две минуты».
- Копия по умолчанию снимается с реплики (`target: prefer-standby`), при её отсутствии — с primary.
- Восстановление не выполняется на месте: создаётся новый кластер с `bootstrap.recovery`.

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: shop-restore
spec:
  instances: 1
  storage:
    size: 200Gi
  bootstrap:
    recovery:
      source: origin
      recoveryTarget:
        targetTime: "2026-12-13T14:32:00+05:00"
  externalClusters:
    - name: origin
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: shop-backup-store
          serverName: shop
```

Цели — `targetTime`, `targetLSN`, `targetXID`, `targetName`, `targetImmediate`, по одной; `exclusive`
останавливает перед целью. Время без зоны читается как UTC, поэтому зону указывают явно.

Общее для всех операторов: манифест кластера не содержит данных. Бэкап — это бакет с копиями и WAL плюс секрет
с ключами к нему; если ключи хранились только в том кластере Kubernetes, который погиб, восстановить базу будет
нечем (см. [kubernetes-and-object-storage](../kubernetes-and-object-storage/index.md)).

## Проверка копии

| Уровень | Чем | Что доказывает |
|---|---|---|
| копия завершилась | код возврата, `pgbackrest info`, `barman check-backup` | файлы записаны |
| архив непрерывен | `pgbackrest check`, `wal-g wal-verify integrity`, `pg_stat_archiver` | WAL доезжает, пропусков нет |
| файлы целы | `pg_verifybackup`, `pgbackrest verify`, `barman verify-backup` | содержимое совпадает с манифестом |
| сервер стартует | тестовое восстановление + запросы | копия пригодна, известно фактическое время |

```bash
pg_verifybackup /backup/full
pg_verifybackup -F t -e /backup/base/2026-12-13
pg_verifybackup -m /backup/manifests/full/backup_manifest -s /backup/full
```

`pg_verifybackup` читает `backup_manifest`, сверяет состав и размеры файлов, пересчитывает контрольные суммы
и через `pg_waldump` проверяет, что нужный для восстановления WAL есть и разбирается. С 19 он читает WAL из
tar-архива (`--wal-path`). Документация прямо оговаривает: проверка не включает и не может включать всё, что
проверит работающий сервер, тестовые восстановления всё равно нужны.

Что проверять после тестового восстановления:

- сервер вышел из recovery и принимает запросы;
- свежесть: `max(created_at)` в таблице с постоянной записью отстаёт от момента копии не больше ожидаемого;
- число строк в ключевых таблицах в разумных границах относительно прода;
- структурная целостность: `pg_amcheck` по индексам и таблицам, чтение всех данных через `pg_dump > /dev/null`;
- время от старта до готовности записано в метрику — это фактический RTA.

Автоматизация и алерты — в [restore-testing](../restore-testing/index.md).

## Сценарии отказов

| Симптом | Причина | Что делать |
|---|---|---|
| растёт `pg_wal`, `failed_count` в `pg_stat_archiver` увеличивается | `archive_command` падает: ключи, место, сеть | чинить архивацию; не удалять сегменты руками — разорвётся цепочка PITR |
| восстановление останавливается раньше цели с ошибкой о недостающем сегменте | пропуск в архиве WAL | восстановиться можно только до пропуска; после устранения причины — новая полная копия |
| `requested recovery stop point is before consistent recovery point` | цель раньше окончания базовой копии | взять более раннюю копию |
| после PITR архивация падает на существующем файле | новый сервер пишет в тот же архив на старой линии времени | у восстановленного в стороне экземпляра архивацию выключить или направить в другой префикс |
| инкрементальная копия падает на отсутствующих WAL summaries | `summarize_wal` выключался либо сводки удалены | полная копия; увеличить `wal_summary_keep_time` |
| копия с реплики висит в конце | нет переключения сегмента | `SELECT pg_switch_wal()` на primary |
| логический дамп падает с `canceling statement due to conflict with recovery` | дамп с реплики, конфликт с применением WAL | отдельная реплика для дампов с `max_standby_streaming_delay = -1` |
| восстановленный сервер стартует, данных за последние часы нет | копия снята с отставшей реплики либо архив отстаёт | алерт на возраст последнего архивированного сегмента |
| `pg_restore` завершился, части объектов нет | ошибки пропущены без `--exit-on-error` | читать итоговое число ошибок; в автоматике — `--exit-on-error` |

## Чек-лист

- Физические копии и архив WAL настроены инструментом с каталогом и политикой хранения, а не скриптом вокруг
  `pg_basebackup`.
- `archive_timeout` задан исходя из RPO; есть алерт на `failed_count` и на возраст `last_archived_time`.
- Репозиторий — вне кластера БД и вне его учётных данных; включены шифрование и защита от удаления.
- Ключ шифрования репозитория хранится отдельно от репозитория и доступен без погибшего кластера.
- Срок хранения покрывает время обнаружения логической ошибки (обычно не меньше 7–14 дней PITR).
- Копии снимаются с реплики, отставание которой контролируется.
- Роли и tablespaces (`pg_dumpall -g`), конфигурация (`postgresql.conf`, `pg_hba.conf`, Patroni) лежат в git или
  в копии.
- Тестовое восстановление с PITR выполняется автоматически, его длительность записывается.
- Перед мажорным обновлением PostgreSQL проверена поддержка новой версии инструментом бэкапа и оператором.
- После обновления мажорной версии снята новая полная копия: старые копии и WAL к новому кластеру неприменимы.

## Источники

- [PostgreSQL 19: Continuous Archiving and Point-in-Time Recovery](https://www.postgresql.org/docs/19/continuous-archiving.html)
- [PostgreSQL 19: Write Ahead Log — archiving, recovery target, WAL summarization](https://www.postgresql.org/docs/19/runtime-config-wal.html)
- [pg_dump](https://www.postgresql.org/docs/19/app-pgdump.html), [pg_dumpall](https://www.postgresql.org/docs/19/app-pg-dumpall.html),
  [pg_restore](https://www.postgresql.org/docs/19/app-pgrestore.html)
- [pg_basebackup](https://www.postgresql.org/docs/19/app-pgbasebackup.html),
  [pg_combinebackup](https://www.postgresql.org/docs/19/app-pgcombinebackup.html),
  [pg_verifybackup](https://www.postgresql.org/docs/19/app-pgverifybackup.html)
- [PostgreSQL 19 Release Notes](https://www.postgresql.org/docs/19/release-19.html)
- [pgBackRest User Guide](https://pgbackrest.org/user-guide.html), [Releases](https://pgbackrest.org/release.html),
  [репозиторий и спонсоры](https://github.com/pgbackrest/pgbackrest)
- [pgBackRest maintenance — обсуждение в pgsql-general](https://www.postgresql.org/message-id/DEBB18A6-E034-4222-B89A-99F3EB6EAF87%40thebuild.com)
- [Percona: Keeping pgBackRest Open, Healthy, and Community Driven](https://www.percona.com/blog/keeping-pgbackrest-open-healthy-and-community-driven/)
- [WAL-G for PostgreSQL](https://github.com/wal-g/wal-g/blob/master/docs/PostgreSQL.md),
  [Storages](https://github.com/wal-g/wal-g/blob/master/docs/STORAGES.md),
  [Releases](https://github.com/wal-g/wal-g/releases)
- [Barman 3.21: Concepts](https://docs.pgbarman.org/release/3.21.0/user_guide/concepts.html),
  [Commands](https://docs.pgbarman.org/release/3.21.0/user_guide/commands.html)
- [CloudNativePG: Backup](https://cloudnative-pg.io/docs/current/backup),
  [Recovery](https://cloudnative-pg.io/docs/current/recovery),
  [Barman Cloud Plugin](https://github.com/cloudnative-pg/plugin-barman-cloud)
