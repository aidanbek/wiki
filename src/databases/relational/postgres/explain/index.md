# Как читать EXPLAIN (ANALYZE, BUFFERS)

Общие сведения о планах — в [execution-plan](../../../performance/query-optimization/execution-plan/index.md), поиск
медленных запросов — в [query-analysis](../../../performance/query-optimization/query-analysis/index.md). Здесь —
разбор настоящих планов по строкам. Все планы получены на PostgreSQL 18.6: таблица `orders` (2 млн строк, 301 MB)
и `customers` (100 тыс. строк). Формат вывода сверен с документацией PostgreSQL 19. Планы приведены с сокращениями:
убраны повторяющиеся строки `Buffers`, блок `Planning` и строки параллельных воркеров; числа не менялись.

## Что запускать

```sql
EXPLAIN (ANALYZE, BUFFERS) SELECT ...;
```

- `EXPLAIN` без `ANALYZE` показывает только оценки и запрос не выполняет.
- `ANALYZE` выполняет запрос на самом деле. Для `INSERT`/`UPDATE`/`DELETE` оборачивайте в `BEGIN; ... ROLLBACK;`.
- `BUFFERS` с PostgreSQL 18 включается вместе с `ANALYZE` автоматически; на более старых версиях его нужно писать
  явно. Без него не видно, сколько страниц прочитано, а это главный показатель.
- `EXPLAIN (GENERIC_PLAN)` (с PostgreSQL 16) строит план для запроса с параметрами `$1`, `$2` без их значений —
  удобно для запросов из `pg_stat_statements`.
- `SETTINGS` добавляет изменённые параметры планировщика, `FORMAT JSON` нужен визуализаторам планов.

## Как устроена строка плана

```text
->  Parallel Seq Scan on orders  (cost=0.00..50964.95 rows=8 width=22) (actual time=2.298..37.978 rows=5.67 loops=3)
```

- `cost=0.00..50964.95` — оценка в условных единицах (1.0 = последовательное чтение одной страницы): стоимость до
  первой строки и полная. Это не миллисекунды; сравнивать можно только планы одного запроса между собой.
- `rows=8` — оценка числа строк на выходе узла; `width` — средний размер строки в байтах.
- `actual time=2.298..37.978` — миллисекунды до первой строки и до последней, в среднем на один проход.
- `rows=5.67 loops=3` — фактическое число строк в среднем на проход и число проходов. Всего строк: 5.67 × 3 = 17.
  Время тоже нужно умножать на `loops`. Дробные значения `rows` выводятся с PostgreSQL 18.
- Стоимость, время и `Buffers` узла включают все его дочерние узлы.

План читается изнутри наружу: самый глубокий узел выполняется первым и отдаёт строки родителю.

## Разбор 1: фильтр и сортировка без индекса

```sql
SELECT id, total, created_at FROM orders
WHERE customer_id = 4242 AND status = 'paid'
ORDER BY created_at DESC LIMIT 20;
```

```text
 Limit  (cost=51965.09..51967.31 rows=19 width=22) (actual time=40.054..42.706 rows=17.00 loops=1)
   Buffers: shared hit=13860 read=24681 written=259
   ->  Gather Merge  (cost=51965.09..51967.31 rows=19 width=22) (actual time=40.052..42.702 rows=17.00 loops=1)
         Workers Planned: 2
         Workers Launched: 2
         ->  Sort  (cost=50965.07..50965.09 rows=8 width=22) (actual time=38.038..38.040 rows=5.67 loops=3)
               Sort Key: created_at DESC
               Sort Method: quicksort  Memory: 25kB
               ->  Parallel Seq Scan on orders  (cost=0.00..50964.95 rows=8 width=22) (actual time=2.298..37.978 rows=5.67 loops=3)
                     Filter: ((customer_id = 4242) AND (status = 'paid'::text))
                     Rows Removed by Filter: 666661
                     Buffers: shared hit=13784 read=24681 written=259
 Planning Time: 0.340 ms
 Execution Time: 42.758 ms
```

- `Parallel Seq Scan` + `Rows Removed by Filter: 666661` при `loops=3`: три процесса прочитали по 666 тыс. строк
  и выбросили почти все. Прочитано 2 млн строк ради 17 — прямое указание на недостающий индекс.
- `Buffers: shared hit=13860 read=24681` — 38 541 страница по 8 kB, то есть вся таблица (301 MB). `hit` — страница
  нашлась в shared buffers, `read` — пришлось запрашивать у ОС. Время при холодном кэше будет в разы хуже, а
  число страниц останется тем же, поэтому сравнивать планы надёжнее по буферам, чем по миллисекундам.
- `Workers Launched: 2` — запрос занял три ядра. 42 ms выглядят терпимо, но под нагрузкой параллельных воркеров на
  всех не хватит (`max_parallel_workers` — 8 по умолчанию), и запрос станет втрое медленнее.
- Оценка (`rows=8`) и факт (`5.67`) совпадают: планировщик не ошибся, ему просто не из чего выбирать.

После `CREATE INDEX orders_customer_created_idx ON orders (customer_id, created_at DESC)`:

```text
 Limit  (cost=87.87..87.92 rows=20 width=22) (actual time=0.176..0.178 rows=17.00 loops=1)
   Buffers: shared hit=6 read=16
   ->  Sort  (cost=87.87..87.92 rows=20 width=22) (actual time=0.175..0.176 rows=17.00 loops=1)
         Sort Key: created_at DESC
         Sort Method: quicksort  Memory: 26kB
         ->  Bitmap Heap Scan on orders  (cost=4.59..87.43 rows=20 width=22) (actual time=0.087..0.166 rows=17.00 loops=1)
               Recheck Cond: (customer_id = 4242)
               Filter: (status = 'paid'::text)
               Rows Removed by Filter: 2
               Heap Blocks: exact=19
               ->  Bitmap Index Scan on orders_customer_created_idx  (cost=0.00..4.58 rows=21 width=0) (actual time=0.016..0.016 rows=19.00 loops=1)
                     Index Cond: (customer_id = 4242)
                     Index Searches: 1
                     Buffers: shared read=3
 Execution Time: 0.192 ms
```

- 22 страницы вместо 38 541. `Bitmap Index Scan` нашёл в индексе 19 строк клиента за 3 страницы, `Bitmap Heap Scan`
  сходил за ними в 19 страниц таблицы (`Heap Blocks: exact=19`).
- `Index Cond` — условие, по которому идёт поиск в индексе. `Filter` — условие, которое проверяется уже на
  прочитанных строках. `status = 'paid'` попал в `Filter` и отбросил 2 строки — это дёшево. Если бы
  `Rows Removed by Filter` был большим, колонку стоило бы добавить в индекс.
- Сортировка осталась, хотя индекс упорядочен по `created_at`: для 20 строк планировщик счёл bitmap + сортировку
  в памяти дешевле обхода индекса по порядку. Это нормально. При тысячах заказов на клиента он выбрал бы
  `Index Scan` без узла `Sort`.

## Разбор 2: ошибка оценки

```sql
SELECT c.id, count(*), sum(o.total)
FROM customers c JOIN orders o ON o.customer_id = c.id
WHERE c.city = 'city_17' AND c.country = 'country_1'
GROUP BY c.id;
```

```text
 GroupAggregate  (cost=4558.55..4563.65 rows=24 width=44) (actual time=50.642..51.662 rows=500.00 loops=1)
   Buffers: shared hit=4627 read=7701 written=3017
   ->  Sort  (cost=4558.55..4559.75 rows=480 width=10) (actual time=50.626..50.921 rows=9859.00 loops=1)
         Sort Key: c.id
         Sort Method: quicksort  Memory: 693kB
         ->  Nested Loop  (cost=4.59..4537.18 rows=480 width=10) (actual time=0.241..49.612 rows=9859.00 loops=1)
               ->  Seq Scan on customers c  (cost=0.00..2435.00 rows=24 width=4) (actual time=0.033..5.559 rows=500.00 loops=1)
                     Filter: ((city = 'city_17'::text) AND (country = 'country_1'::text))
                     Rows Removed by Filter: 99500
               ->  Bitmap Heap Scan on orders o  (cost=4.59..87.38 rows=21 width=10) (actual time=0.021..0.086 rows=19.72 loops=500)
                     Recheck Cond: (c.id = customer_id)
                     Heap Blocks: exact=9856
                     ->  Bitmap Index Scan on orders_customer_created_idx  (cost=0.00..4.58 rows=21 width=0) (actual time=0.006..0.006 rows=19.72 loops=500)
                           Index Cond: (customer_id = c.id)
                           Index Searches: 500
 Execution Time: 51.702 ms
```

- Искать нужно самый глубокий узел, где оценка расходится с фактом. Здесь это `Seq Scan on customers`: `rows=24`
  против `rows=500.00`, ошибка в 20 раз. Всё, что выше, унаследовало её: `Nested Loop` ждал 480 строк, получил 9859.
- Причина: город однозначно определяет страну, а планировщик считает условия независимыми и перемножает их
  селективности (1/200 × 1/20 вместо 1/200).
- `loops=500` у внутренней стороны `Nested Loop`: внутренний узел выполнен 500 раз, его время 0.086 ms × 500 = 43 ms
  — это почти всё время запроса. Планировщик рассчитывал на 24 прохода.

Здесь ошибка стоила десятков миллисекунд, но механизм тот же, что у запросов, которые «внезапно» выполняются
минутами: `Nested Loop` выбран под оценку «несколько строк», а строк оказываются сотни тысяч. Исправление —
рассказать планировщику о зависимости колонок:

```sql
CREATE STATISTICS customers_city_country (dependencies, ndistinct) ON city, country FROM customers;
ANALYZE customers;
```

```text
 HashAggregate  (cost=41839.01..41845.25 rows=499 width=44) (actual time=22.030..22.169 rows=500.00 loops=1)
   ->  Nested Loop  (cost=0.43..41764.16 rows=9980 width=10) (actual time=0.105..20.803 rows=9859.00 loops=1)
         ->  Seq Scan on customers c  (cost=0.00..2435.00 rows=499 width=4) (actual time=0.088..4.218 rows=500.00 loops=1)
         ->  Index Scan using orders_customer_created_idx on orders o  (cost=0.43..78.61 rows=21 width=10) (actual time=0.005..0.031 rows=19.72 loops=500)
               Index Cond: (customer_id = c.id)
 Execution Time: 22.225 ms
```

Оценки сошлись с фактом (499 против 500, 9980 против 9859), планировщик сменил `Sort` + `GroupAggregate` на
`HashAggregate`, время упало вдвое. Обратите внимание: `cost` вырос с 4563 до 41845. Стоимость первого плана была
занижена из-за неверной оценки; сравнивать `cost` планов с разными оценками строк бессмысленно.

## Узлы и на что в них смотреть

| Узел | Когда выбирается | На что смотреть |
|---|---|---|
| `Seq Scan` | нужна заметная доля таблицы или нет подходящего индекса | `Rows Removed by Filter` намного больше `rows` |
| `Index Scan` | мало строк; нужен порядок индекса | `Filter` с большим `Rows Removed` — условие не попало в `Index Cond` |
| `Index Only Scan` | все колонки запроса есть в индексе | `Heap Fetches` больше нуля — страницы не all-visible, нужен `VACUUM` |
| `Bitmap Index Scan` + `Bitmap Heap Scan` | среднее число строк; объединение нескольких индексов | `Heap Blocks: lossy=N` — не хватило `work_mem`, строки перепроверяются |
| `Nested Loop` | внешняя сторона мала, по внутренней есть индекс | `loops` у внутреннего узла; расхождение оценки на внешней стороне |
| `Hash Join` | соединение по равенству больших наборов | `Batches` больше 1 — хеш-таблица не поместилась в память и ушла на диск |
| `Merge Join` | обе стороны уже отсортированы по ключу соединения | узлы `Sort` под ним и их `Sort Method` |
| `Memoize` | над внутренней стороной `Nested Loop`, когда значения параметра повторяются | `Hits` против `Misses`; `Evictions` больше нуля — кэш не помещается в память |
| `Sort` | `ORDER BY`, `Merge Join`, `GroupAggregate` | `Sort Method: external merge  Disk: 16976kB` — сортировка на диске |
| `Gather`, `Gather Merge` | параллельное выполнение | `Workers Launched` меньше `Workers Planned` |

Ещё несколько строк, которые легко понять неправильно:

- `Index Cond` не гарантирует эффективности. В одном из планов на этой базе `Index Only Scan` по индексу
  `(customer_id, created_at)` с условием только на `created_at` показал `Buffers: shared hit=545 read=7124` —
  прочитан весь индекс (60 MB), потому что ведущая колонка в условии не участвует. Смотрите на буферы.
- `Index Searches: N` (с PostgreSQL 18) — число спусков по индексу: больше одного при `IN (...)` и при skip scan.
- `Heap Fetches: 38` в `Index Only Scan` появился сразу после `UPDATE` 19 строк: страницы перестали быть
  all-visible, и за каждой версией пришлось идти в таблицу.
- `temp read=2734 written=6150` в `Buffers` — запрос писал временные файлы; порог задаёт `work_mem` (4 MB по
  умолчанию, для хеш-таблиц умножается на `hash_mem_multiplier` = 2). `work_mem` выделяется на каждый узел
  сортировки или хеширования в каждом процессе, поэтому глобально его поднимают осторожно.
- Узел `Limit`: дочерние узлы показывают оценки так, будто выполняются до конца, хотя `Limit` остановил их раньше.
  Это не ошибка оценки.
- Блок `JIT` в конце плана: компиляция выражений. На PostgreSQL 18 включена по умолчанию и срабатывает на дорогих
  запросах; в PostgreSQL 19 по умолчанию выключена.

### Memoize

Узел появился в PostgreSQL 14. Он стоит между `Nested Loop` и параметризованным сканом внутренней стороны и
кэширует результат скана по значению параметра: если внешняя сторона снова приносит тот же ключ, внутренний скан
не выполняется. Выгоден, когда внешних строк много, а разных значений ключа мало (заказы → покупатели, позиции →
товары). Вид узла в `EXPLAIN (ANALYZE)` (формат строк по документации и исходному выводу PostgreSQL, числа
условные):

```text
Nested Loop  (cost=0.44..2412.50 rows=10000 width=48) (actual time=0.031..9.214 rows=10000.00 loops=1)
  ->  Seq Scan on orders o  (cost=0.00..1887.00 rows=10000 width=24) (actual time=0.012..3.105 rows=10000.00 loops=1)
        Filter: (created_at >= '2026-12-01'::date)
  ->  Memoize  (cost=0.44..0.52 rows=1 width=24) (actual time=0.000..0.000 rows=1.00 loops=10000)
        Cache Key: o.customer_id
        Cache Mode: logical
        Hits: 9500  Misses: 500  Evictions: 0  Overflows: 0  Memory Usage: 62kB
        ->  Index Scan using customers_pkey on customers c  (cost=0.43..0.51 rows=1 width=24) (actual time=0.004..0.004 rows=1.00 loops=500)
              Index Cond: (id = o.customer_id)
```

- `loops=10000` у `Memoize` и `loops=500` у скана под ним: внутренний скан выполнялся только при промахах.
  `Hits + Misses` равно числу обращений, `Misses` — числу реальных выполнений дочернего узла.
- `Cache Key` — выражения внешней стороны, по которым строится хеш-таблица. `Cache Mode: logical` сравнивает
  ключи оператором равенства типа, `binary` — побайтно (нужен, когда условие соединения не сводится к
  равенству).
- `Evictions` — записи, вытесненные по LRU: кэш ограничен `work_mem × hash_mem_multiplier`. Много вытеснений
  при малом числе попаданий — кэш работает вхолостую, узел только добавляет накладные расходы.
- `Overflows` — случаи, когда результат для одного ключа целиком не поместился в отведённую память и не был
  сохранён.
- С PostgreSQL 19 `EXPLAIN` показывает и оценки планировщика, по которым узел был выбран (ожидаемая ёмкость
  кэша, число разных ключей, число обращений, доля попаданий), — их сравнивают с фактическими `Hits`/`Misses`.

Планировщик выбирает `Memoize` по оценке числа разных значений ключа (`n_distinct`). Если она занижена, кэш
создаётся там, где почти все обращения — промахи; лечится так же, как любая ошибка оценки: `ANALYZE`, расширенная
статистика `ndistinct`, ручное `ALTER TABLE ... ALTER COLUMN ... SET (n_distinct = ...)`. Проверить гипотезу
«без кэша быстрее» — `SET enable_memoize = off` в сессии.

## Причины плохого плана и что делать

| Симптом в плане | Причина | Действие |
|---|---|---|
| оценка расходится с фактом на базовом скане | устаревшая статистика | `ANALYZE t`; снизить `autovacuum_analyze_scale_factor` на таблицу |
| то же при свежей статистике, перекошенные данные | мало корзин гистограммы (`default_statistics_target` = 100) | `ALTER TABLE t ALTER COLUMN c SET STATISTICS 500; ANALYZE t` |
| ошибка на условии по нескольким колонкам | зависимые колонки | `CREATE STATISTICS ... (dependencies, ndistinct, mcv)` |
| ошибка на `WHERE f(col) = ...` | нет статистики по выражению | индекс по выражению (собирает статистику) либо `CREATE STATISTICS` по выражению |
| `Seq Scan` при наличии индекса | индекс не подходит (функция над колонкой, другой тип, `LIKE '%x'`) либо строк слишком много | переписать условие или сделать подходящий [индекс](../index-types/index.md) |
| `Seq Scan` вместо индекса, хотя данные в кэше или на быстром диске | `random_page_cost` = 4 завышает цену чтения по индексу | снижать и проверять на своих запросах; для базы, целиком помещающейся в память, — вплоть до `seq_page_cost` |
| быстрый в `psql`, медленный из приложения | generic plan у prepared statement; другие значения параметров | `EXPLAIN (GENERIC_PLAN)`; `plan_cache_mode = force_custom_plan` |
| `ORDER BY ... LIMIT` идёт по индексу сортировки и отбрасывает миллионы строк | планировщик ждал, что подходящие строки встретятся быстро | составной индекс под фильтр и сортировку |
| большое `Planning Time` | много партиций или соединений | ключ партиционирования в `WHERE`; меньше партиций |

Для проверки гипотезы «а что, если без этого узла» есть переключатели `SET enable_seqscan = off`,
`enable_nestloop`, `enable_hashjoin` и другие. `enable_seqscan = off` не запрещает последовательное чтение, а
делает его нежелательным: если другого способа нет, планировщик всё равно его выберет (на PostgreSQL 18 такой
узел помечен в плане `Disabled: true`). Это инструмент диагностики в сессии, а не настройка для `postgresql.conf`.

Ограничения самого `EXPLAIN ANALYZE`: замер времени на каждом узле добавляет накладные расходы (на запросах с
миллионами строк заметные — сравните с `TIMING OFF`); время передачи результата клиенту не входит; план на
маленькой тестовой таблице ничего не говорит о плане на боевой — нужен сопоставимый объём и распределение данных.

## Источники

- [Using EXPLAIN](https://www.postgresql.org/docs/current/using-explain.html)
- [Statistics Used by the Planner](https://www.postgresql.org/docs/current/planner-stats.html)
- [Index-Only Scans and Covering Indexes](https://www.postgresql.org/docs/current/indexes-index-only-scans.html)
- [Multicolumn Indexes](https://www.postgresql.org/docs/current/indexes-multicolumn.html)
- [The Cumulative Statistics System](https://www.postgresql.org/docs/current/monitoring-stats.html)
- [Query Planning: configuration](https://www.postgresql.org/docs/current/runtime-config-query.html)
- [PostgreSQL 14 Release Notes: Memoize](https://www.postgresql.org/docs/release/14.0/)
- [PostgreSQL 19 Release Notes](https://www.postgresql.org/docs/current/release-19.html)
