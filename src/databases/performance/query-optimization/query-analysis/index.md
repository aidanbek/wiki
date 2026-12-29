# Query Analysis

Какие запросы исправлять первыми. Самый медленный запрос редко самый дорогой: 5 мс, вызванные миллион раз, важнее одного
отчёта на минуту.

| Инструмент | Отвечает на вопрос |
|---|---|
| `pg_stat_statements` | что нагружает базу в сумме |
| `log_min_duration_statement` | что было медленным вчера в 14:05, с параметрами |
| `auto_explain` | какой план был у него в тот момент |
| `pg_stat_activity` | что выполняется и ждёт прямо сейчас |

## `pg_stat_statements`

```ini
shared_preload_libraries = 'pg_stat_statements,auto_explain'
track_io_timing = on
```

После рестарта — `CREATE EXTENSION pg_stat_statements` в нужной базе. Константы в тексте заменяются на `$1`, поэтому одинаковые
запросы складываются.

### Срезы

Что нагружает сервер:

```sql
SELECT left(query, 80) AS query, calls,
       round(total_exec_time::numeric) AS total_ms,
       round(mean_exec_time::numeric, 1) AS mean_ms,
       round((100 * total_exec_time / sum(total_exec_time) OVER ())::numeric, 1) AS pct
FROM pg_stat_statements
WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database())
ORDER BY total_exec_time DESC
LIMIT 20;
```

Остальные срезы — тот же запрос с другой сортировкой:

| Сортировка | Находит | Что делать |
|---|---|---|
| `mean_exec_time` при `calls > 100` | медленные для пользователя | план |
| `calls` | N+1, опросы, проверки | убрать вызовы, кэш |
| `shared_blks_read` | читают мимо кэша PostgreSQL | индекс |
| `temp_blks_written` | сортировки и хеши на диск | индекс, `work_mem` |
| `wal_bytes` | много пишут | пачки, лишние индексы |
| `stddev_exec_time` | то быстро, то медленно | разные планы, блокировки |

В тесте запрос с сортировкой 1,5 млн строк записал 66 МБ временных файлов, а подсчёт по статусу прочитал 65 МБ мимо кэша:
по времени они отличались в три раза, а лечатся по-разному.

Среднее скрывает хвост: перцентилей здесь нет. p99 берут из [метрик приложения](../../../../infrastructure/observability/index.md).

### Подробности

- `id IN (1,2,3)` и `id IN (1,2,3,4,5)` до PostgreSQL 18 — две разные записи. Приложение со списками разной длины вытесняет
  всё остальное.
- `pg_stat_statements.max` — 5000. Растущий `dealloc` в `pg_stat_statements_info` значит, что записи вытесняются и сумма
  занижена.
- `track = top` не показывает запросы внутри функций. Для них — `all`.
- Упавшие и отменённые по таймауту запросы не учитываются. Самые плохие можно не увидеть вовсе: ищите их в журнале.
- Время ожидания блокировки входит в `total_exec_time`.
- На реплике статистика своя.

### Сравнение «до и после»

Числа копятся с последнего сброса. `SELECT pg_stat_statements_reset()` прост, но стирает историю для всех. Лучше собирать
счётчики в Prometheus и смотреть прирост: `postgres_exporter` умеет их отдавать, число запросов ограничивают первыми
двадцатью, иначе меток станет слишком много.

## Журнал медленных запросов

```sql
ALTER SYSTEM SET log_min_duration_statement = '500ms';
ALTER SYSTEM SET log_lock_waits = on;
ALTER SYSTEM SET log_temp_files = '10MB';
SELECT pg_reload_conf();
```

- Порог 0 на нагруженной базе заполнит диск. Для выборки есть `log_min_duration_sample` и `log_statement_sample_rate`.
- В журнал попадают значения параметров, в том числе телефоны и имена. Ограничивают `log_parameter_max_length` или доступ к
  журналу.
- `log_line_prefix` с `%a` показывает `application_name`: видно, сайт это или воркер.

Чтобы связать запрос с кодом, в него добавляют комментарий с маршрутом. В `pg_stat_statements` остаётся комментарий первого
вызова, поэтому `trace_id` туда не пишут.

## `auto_explain`

```ini
auto_explain.log_min_duration = '1s'
auto_explain.log_analyze = on
auto_explain.log_timing = off
```

План записывается в момент проблемы. Это важно, когда вручную запрос быстрый: параметры и статистика уже другие.

`log_analyze` замеряет **все** запросы, а не только медленные. `log_timing = off` убирает основную часть накладных расходов:
останутся числа строк, но не время узлов.

## Порядок разбора

1. Жалоба «всё медленно» — `pg_stat_activity`: ждут или работают?
2. Работают — первые пять по `total_exec_time`.
3. Для каждого: проблема в числе вызовов или в длительности?
4. Длительность — план с параметрами из журнала.
5. Исправление, проверка прироста через день.

## Проверка примеров

PostgreSQL 17: срезы, разные длины `IN`, `auto_explain`. Экспорт в Prometheus и выборочный журнал не запускались. Изменение в
PostgreSQL 18 — по памяти.

## См. также

- [Query optimization](../index.md) — частые причины и исправления.
- [EXPLAIN](../../../relational/postgres/explain/index.md), [Snippets](../../../relational/postgres/snippets/index.md).

## Источники

- [PostgreSQL: pg_stat_statements](https://www.postgresql.org/docs/current/pgstatstatements.html)
- [PostgreSQL: auto_explain](https://www.postgresql.org/docs/current/auto-explain.html)
- [PostgreSQL: Error Reporting and Logging](https://www.postgresql.org/docs/current/runtime-config-logging.html)
