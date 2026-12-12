# VACUUM и autovacuum

`VACUUM` убирает мёртвые версии строк, которые оставляет [MVCC](../mvcc/index.md), и замораживает старые
transaction ID. Без него таблицы и индексы пухнут (bloat), а в пределе кластер перестаёт принимать запись из-за
transaction ID wraparound. Параметры и формулы сверены с документацией PostgreSQL 19 (актуальная с 19 ноября 2026),
примеры выполнены на 18.6; отличия версий отмечены в тексте.

## Что делает обычный VACUUM

- Помечает место мёртвых версий свободным для повторного использования (free space map). Файл таблицы при этом не
  уменьшается; операционной системе возвращаются только пустые страницы в самом конце файла.
- Удаляет ссылки на мёртвые версии из индексов.
- Обновляет visibility map: страницы «all-visible» (нужны для Index Only Scan) и «all-frozen».
- Замораживает старые версии и продвигает `relfrozenxid` таблицы.

Блокировка — `SHARE UPDATE EXCLUSIVE`: чтение и запись продолжаются, но `ALTER TABLE` и второй `VACUUM` той же
таблицы ждут. Усечение хвоста файла кратко берёт `ACCESS EXCLUSIVE`; его отключают опцией `TRUNCATE false` или
параметром `vacuum_truncate`. Внутри транзакции `VACUUM` не запускается.

Как выглядит bloat: в таблице 200 000 строк обновлены все строки, пока открыта чужая транзакция.

| Момент | Размер таблицы | Индекс PK |
|---|---|---|
| после загрузки | 28 MB | 4408 kB |
| после `UPDATE` всех строк и `VACUUM` | 57 MB | 8792 kB |
| после `VACUUM FULL` (с `fillfactor = 85`) | 34 MB | 4408 kB |

После `VACUUM` место внутри файла свободно (`pgstattuple` показал `free_percent = 50`), но размер на диске прежний.
Это нормальное рабочее состояние: следующие вставки и обновления займут свободное место. Проблема начинается,
когда свободного места стабильно больше, чем нужно нагрузке.

## Когда срабатывает autovacuum

Launcher раз в `autovacuum_naptime` (1 мин) запускает воркеры по базам; воркер обрабатывает таблицы, перешедшие
порог. Формулы:

```text
vacuum threshold        = min(autovacuum_vacuum_max_threshold,
                              autovacuum_vacuum_threshold + autovacuum_vacuum_scale_factor * reltuples)
vacuum insert threshold = autovacuum_vacuum_insert_threshold
                          + autovacuum_vacuum_insert_scale_factor * reltuples * доля незамороженных страниц
analyze threshold       = autovacuum_analyze_threshold + autovacuum_analyze_scale_factor * reltuples
```

| Параметр | По умолчанию |
|---|---|
| `autovacuum_vacuum_threshold` / `autovacuum_vacuum_scale_factor` | 50 / 0.2 |
| `autovacuum_vacuum_insert_threshold` / `autovacuum_vacuum_insert_scale_factor` | 1000 / 0.2 |
| `autovacuum_analyze_threshold` / `autovacuum_analyze_scale_factor` | 50 / 0.1 |
| `autovacuum_vacuum_max_threshold` (с PostgreSQL 18) | 100 000 000 |
| `autovacuum_max_workers` / `autovacuum_worker_slots` (с 18) | 3 / 16 |
| `autovacuum_vacuum_cost_delay` / `autovacuum_vacuum_cost_limit` | 2 ms / -1 (берётся `vacuum_cost_limit` = 200) |
| `autovacuum_freeze_max_age` | 200 000 000 |

С дефолтами таблица на 10 млн строк дождётся очистки после 50 + 0.2 × 10 000 000 ≈ 2 млн мёртвых версий, а на
100 млн — после 20 млн. Для больших и часто обновляемых таблиц это слишком поздно, поэтому порог задают на таблицу:

```sql
ALTER TABLE events SET (
    autovacuum_vacuum_scale_factor = 0.01,
    autovacuum_vacuum_threshold = 1000,
    autovacuum_analyze_scale_factor = 0.02,
    autovacuum_vacuum_cost_delay = 0
);
SELECT relname, reloptions FROM pg_class WHERE reloptions IS NOT NULL AND relkind = 'r';
```

Изменение этих параметров берёт только `SHARE UPDATE EXCLUSIVE` и не блокирует запросы.

Скорость ограничена стоимостной моделью: страница из буфера стоит 1, чтение с диска — 2, загрязнение чистой
страницы — 20; набрав `cost_limit`, воркер спит `cost_delay`. Лимит делится между работающими воркерами, поэтому
увеличение `autovacuum_max_workers` без увеличения лимита не ускоряет очистку, а только дробит бюджет. Ручной
`VACUUM` по умолчанию не тормозится (`vacuum_cost_delay = 0`). Память под список мёртвых версий — `autovacuum_work_mem`
(-1, то есть `maintenance_work_mem`, по умолчанию 64 MB).

В PostgreSQL 19 autovacuum выбирает порядок таблиц по оценке срочности (веса `autovacuum_*_score_weight`,
представление `pg_stat_autovacuum_scores`) и умеет обрабатывать индексы параллельно
(`autovacuum_max_parallel_workers`, по умолчанию 0 — выключено).

## Почему autovacuum не справляется

| Симптом | Причина | Что делать |
|---|---|---|
| В логе `N are dead but not yet removable`, `n_dead_tup` не падает | удерживается горизонт xmin | найти держателя запросом из [mvcc](../mvcc/index.md): долгая транзакция, слот, prepared transaction |
| `last_autovacuum` давний, мёртвых версий много | порог слишком высок для размера таблицы | снизить `scale_factor` на таблицу |
| autovacuum идёт часами | троттлинг, мало памяти, много индексов | `autovacuum_vacuum_cost_delay = 0` на таблицу, поднять `maintenance_work_mem` |
| autovacuum стартует и не завершается | его прерывают конфликтующие блокировки (DDL, `LOCK TABLE`) | разнести миграции и очистку; anti-wraparound vacuum не прерывается |
| таблица вычищена, индекс раздут | страница B-tree освобождается, только когда опустеет целиком | `REINDEX INDEX CONCURRENTLY` |

## Freeze и transaction ID wraparound

Transaction ID — 32-битный счётчик, сравнение идёт по кругу: для любой транзакции около 2 млрд ID «в прошлом» и
столько же «в будущем». Если версия строки старше 2 млрд транзакций, она внезапно окажется «в будущем» и пропадёт
из видимости. Чтобы этого не случилось, `VACUUM` помечает старые версии замороженными (frozen) — видимыми всегда.

- `vacuum_freeze_min_age` (50 млн) — версии старше этого возраста замораживаются при обычном проходе.
- `vacuum_freeze_table_age` (150 млн) — при таком возрасте `relfrozenxid` проход становится агрессивным: читает
  все страницы, не помеченные all-frozen.
- `autovacuum_freeze_max_age` (200 млн) — autovacuum запускается принудительно, даже если он выключен; такой
  проход не уступает конфликтующим блокировкам.
- `vacuum_failsafe_age` (1.6 млрд) — аварийный режим: без троттлинга и без обработки индексов.

Если и это не помогло: когда до wraparound остаётся менее 100 млн транзакций (в версиях до 19 — 40 млн), сервер
пишет предупреждения, а когда остаётся менее 3 млн — отказывается выдавать новые ID:

```text
WARNING:  database "mydb" must be vacuumed within 99985967 transactions
ERROR:  database is not accepting commands that assign new transaction IDs to avoid wraparound data loss in database "mydb"
```

Чтение при этом работает, запись — нет. Порядок действий из документации: завершить старые prepared transactions,
завершить долгие транзакции, удалить зависшие replication slots, выполнить обычный `VACUUM` в этой базе (не
`VACUUM FULL` и не `VACUUM FREEZE`). Однопользовательский режим для этого больше не нужен.

То же самое есть для multixact ID (совместные блокировки строк): `autovacuum_multixact_freeze_max_age` — 400 млн.

Возраст нужно мониторить. Значение, заметно превышающее `autovacuum_freeze_max_age`, означает, что принудительный
autovacuum не справляется, и это повод для алерта задолго до предупреждений сервера:

```sql
SELECT datname, age(datfrozenxid) AS xid_age FROM pg_database ORDER BY 2 DESC;

SELECT c.oid::regclass AS table_name,
       greatest(age(c.relfrozenxid), age(t.relfrozenxid)) AS xid_age,
       pg_size_pretty(pg_table_size(c.oid)) AS size
FROM pg_class c
LEFT JOIN pg_class t ON c.reltoastrelid = t.oid
WHERE c.relkind IN ('r', 'm')
ORDER BY 2 DESC
LIMIT 20;
```

Таблицы, в которые только вставляют, тоже нужно замораживать; для этого существует порог по вставкам
(`autovacuum_vacuum_insert_*`). После массовой загрузки дешевле сразу выполнить `VACUUM (FREEZE, ANALYZE)`, чем
получить агрессивный проход всей таблицы под нагрузкой через 200 млн транзакций.

## Диагностика

Кандидаты на внимание:

```sql
SELECT s.relname, s.n_live_tup, s.n_dead_tup,
       round(100.0 * s.n_dead_tup / nullif(s.n_live_tup + s.n_dead_tup, 0), 1) AS dead_pct,
       s.last_autovacuum, s.last_vacuum, s.autovacuum_count, age(c.relfrozenxid) AS xid_age
FROM pg_stat_user_tables s
JOIN pg_class c ON c.oid = s.relid
ORDER BY s.n_dead_tup DESC
LIMIT 20;
```

`n_live_tup` и `n_dead_tup` — оценки, а не точный подсчёт. Колонки `total_vacuum_time` и `total_autovacuum_time`
(с PostgreSQL 18) показывают, сколько времени уходит на очистку таблицы.

Что делает `VACUUM` прямо сейчас:

```sql
SELECT p.pid, p.relid::regclass AS tbl, p.phase,
       round(100.0 * p.heap_blks_scanned / nullif(p.heap_blks_total, 0), 1) AS scanned_pct,
       p.index_vacuum_count, a.query
FROM pg_stat_progress_vacuum p
JOIN pg_stat_activity a USING (pid);
```

Фазы: `scanning heap` → `vacuuming indexes` → `vacuuming heap` → `cleaning up indexes` → `truncating heap`.
`index_vacuum_count` больше 1 означает, что список мёртвых версий не поместился в память и индексы обходятся
повторно — повод поднять `maintenance_work_mem`. В PostgreSQL 19 добавлены колонки `mode` (`normal`, `aggressive`,
`failsafe`) и `started_by` (`manual`, `autovacuum`, `autovacuum_wraparound`).

Как читать `VACUUM (VERBOSE)` — тот же текст autovacuum пишет в лог, если проход длился дольше
`log_autovacuum_min_duration` (10 мин на PostgreSQL 18):

```text
pages: 0 removed, 7273 remain, 7273 scanned (100.00% of total), 0 eagerly scanned
tuples: 200000 removed, 200000 remain, 0 are dead but not yet removable
removable cutoff: 780, which was 0 XIDs old when operation ended
visibility map: 7273 pages set all-visible, 3636 pages set all-frozen (0 were all-visible)
index scan needed: 3637 pages from table (50.01% of total) had 200000 dead item identifiers removed
```

- `are dead but not yet removable` больше нуля — горизонт удерживается.
- `removable cutoff ... XIDs old` — насколько отстаёт горизонт; тысячи и миллионы означают долгую транзакцию или
  слот.
- `scanned` заметно меньше 100% — остальные страницы пропущены по visibility map, это хорошо.

Точный замер bloat даёт расширение `pgstattuple`: `pgstattuple('t')` читает таблицу целиком,
`pgstattuple_approx('t')` пропускает all-visible страницы и работает быстрее; для B-tree — `pgstatindex('idx')` с
`avg_leaf_density` (в примере выше плотность листьев упала до 45% при дефолтном fillfactor 90).

## Когда нужна перезапись таблицы

Обычный `VACUUM` не сжимает файл. Перезапись оправдана, когда bloat разовый и большой: после массового удаления,
после долгого периода с неработавшей очисткой, когда место нужно вернуть диску. Если bloat воспроизводится после
каждой перезаписи — чинить нужно причину (пороги, длинные транзакции), а не симптом.

| Способ | Блокировка | Замечания |
|---|---|---|
| `VACUUM FULL` | `ACCESS EXCLUSIVE` на всё время | нужно место под копию таблицы; в PostgreSQL 19 помечен deprecated |
| `REPACK` (PostgreSQL 19) | `ACCESS EXCLUSIVE` на всё время | заменяет `VACUUM FULL` и `CLUSTER`; `USING INDEX` упорядочивает строки |
| `REPACK (CONCURRENTLY)` (PostgreSQL 19) | `SHARE UPDATE EXCLUSIVE`, `ACCESS EXCLUSIVE` кратко в конце | нужен PK или replica identity по индексу; не для партиционированных и `UNLOGGED` таблиц; не в транзакции |
| `pg_repack` (расширение) | `ACCESS EXCLUSIVE` кратко в начале и в конце | нужен PK или UNIQUE по NOT NULL; версия 1.5.3 поддерживает PostgreSQL до 18 |
| `REINDEX INDEX CONCURRENTLY` | не блокирует запись | когда раздут только индекс |

Общее для всех вариантов перезаписи: нужно свободное место не меньше размера таблицы с индексами (у `pg_repack` —
около двукратного); операция идёт как одна длинная транзакция и сама удерживает горизонт для остальных таблиц;
финальная `ACCESS EXCLUSIVE` встаёт в очередь блокировок, поэтому нужен `lock_timeout` (у `pg_repack` —
`--wait-timeout`, см. [locks](../locks/index.md)). `REPACK (CONCURRENTLY)` не MVCC-безопасен: транзакции со
снимком, взятым до начала, после завершения увидят таблицу пустой.

## Источники

- [Routine Vacuuming](https://www.postgresql.org/docs/current/routine-vacuuming.html)
- [Server Configuration: Vacuuming](https://www.postgresql.org/docs/current/runtime-config-vacuum.html)
- [VACUUM](https://www.postgresql.org/docs/current/sql-vacuum.html)
- [REPACK](https://www.postgresql.org/docs/current/sql-repack.html)
- [Progress Reporting](https://www.postgresql.org/docs/current/progress-reporting.html)
- [The Cumulative Statistics System](https://www.postgresql.org/docs/current/monitoring-stats.html)
- [PostgreSQL 19 Release Notes](https://www.postgresql.org/docs/current/release-19.html)
- [pg_repack](https://reorg.github.io/pg_repack/)
