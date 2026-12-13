# Типы индексов PostgreSQL

Общая теория — зачем нужны индексы, цена для записи, leftmost prefix — лежит в
[performance/indexing](../../../performance/indexing/index.md) и её подстраницах
([b-tree](../../../performance/indexing/b-tree/index.md),
[composite-indexes](../../../performance/indexing/composite-indexes/index.md),
[index-strategies](../../../performance/indexing/index-strategies/index.md)). Эта страница — о том, что есть именно
в PostgreSQL: какие методы доступа, какие операторы они обслуживают и какой `CREATE INDEX` писать под конкретный
запрос. Сверено с документацией PostgreSQL 19; примеры и размеры получены на 18.6, таблица `orders` — 2 млн
строк, 301 MB. Фрагменты планов сокращены (убраны оценки стоимости и приведения типов), числа не менялись.

## Что выбрать

| Задача | Метод | Операторы |
|---|---|---|
| равенство, диапазон, сортировка, `LIKE 'abc%'` | B-tree (по умолчанию) | `<` `<=` `=` `>=` `>`, `BETWEEN`, `IN`, `IS NULL` |
| «содержит элемент»: массивы, `jsonb`, полнотекст, `LIKE '%abc%'` через `pg_trgm` | GIN | `@>` `<@` `&&` `?` `@@` |
| пересечение диапазонов и геометрии, ближайшие соседи, exclusion constraints | GiST | `&&` `@>` `<@` `<->` |
| диапазон по огромной таблице, где значение растёт вместе с физическим порядком строк | BRIN | `<` `<=` `=` `>=` `>` |
| только равенство по длинному значению | Hash | `=` |

Размеры на одной и той же таблице показывают порядок величин:

| Индекс | Размер |
|---|---|
| B-tree по `created_at` | 43 MB |
| BRIN по `created_at` | 32 kB |
| B-tree по `created_at`, partial `WHERE status = 'pending'` (1% строк) | 456 kB |
| B-tree по `comment` (текст 38 символов) | 113 MB |
| Hash по `comment` | 64 MB |
| GIN `gin_trgm_ops` по `comment` | 191 MB |
| GIN `jsonb_path_ops` по `attrs` | 9 MB |

## B-tree

Единственный метод, который умеет `UNIQUE`, отдаёт строки в отсортированном порядке и всегда поддерживает Index
Only Scan. Если нет причины выбрать другой — это он.

```sql
CREATE INDEX orders_customer_created_idx ON orders (customer_id, created_at DESC);

SELECT id, total FROM orders WHERE customer_id = 4242 ORDER BY created_at DESC LIMIT 20;
```

Особенности именно PostgreSQL:

- `LIKE 'abc%'` использует обычный B-tree только при collation `C`. В базе с `en_US.UTF-8` запрос
  `WHERE email LIKE 'User42%'` шёл через Seq Scan, пока не появился индекс с классом операторов:
  `CREATE INDEX customers_email_pattern_idx ON customers (email text_pattern_ops)`. Такой индекс не годится для
  `<`/`>` и `ORDER BY` в локали базы, так что иногда нужны оба.
- `NULL` индексируется, `IS NULL` работает по индексу. Уникальный индекс допускает несколько `NULL`; запретить это
  можно через `UNIQUE NULLS NOT DISTINCT` (с PostgreSQL 15).
- Дубликаты ключей хранятся сжато (`deduplicate_items`, включено по умолчанию): индекс по колонке с малым числом
  значений компактнее, чем можно ожидать. `fillfactor` по умолчанию 90.

### Многоколоночный индекс и порядок колонок

Точное правило из документации: область сканирования индекса ограничивают условия равенства по ведущим колонкам
плюс условие неравенства по первой колонке без равенства. Условия по колонкам правее проверяются внутри индекса —
в таблицу за лишними строками ходить не придётся, но читать эту часть индекса всё равно нужно.

Отсюда порядок: колонки с равенством → колонка сортировки или диапазона. Для запроса выше индекс
`(customer_id, created_at DESC)` сразу отдаёт нужные 20 строк; индекс `(created_at, customer_id)` заставил бы
читать все заказы по времени.

Что бывает, когда ведущая колонка в условии не участвует: запрос за неделю по `created_at` пошёл по индексу
`(customer_id, created_at)` как Index Only Scan и прочитал 7669 страниц — весь индекс целиком.

Skip scan (с PostgreSQL 18) частично снимает ограничение: B-tree перебирает значения ведущей колонки и для каждого
делает отдельный поиск. Индекс `(status, created_at)`, запрос только по `created_at`:

```text
 Index Only Scan using orders_status_created_idx on orders (actual time=0.040..0.233 rows=2880.00 loops=1)
   Index Cond: ((created_at >= '2025-06-01 00:00:00+05') AND (created_at < '2025-06-02 00:00:00+05'))
   Index Searches: 7
   Buffers: shared hit=11 read=24
```

`Index Searches: 7` при трёх значениях `status` — несколько спусков по индексу вместо одного. Работает это только
при малом числе различных значений ведущей колонки; когда их тысячи, планировщик выберет Seq Scan. Проектировать
индексы в расчёте на skip scan не стоит.

Направление сортировки важно только при смешанном порядке: `ORDER BY a ASC, b DESC` требует индекса
`(a ASC, b DESC)` или зеркального. Индекс читается в обе стороны, поэтому для `ORDER BY a DESC, b DESC` подходит
обычный `(a, b)`. Больше трёх колонок в индексе полезны редко.

## Partial index

Индекс по части строк. Запрос использует его, если его `WHERE` гарантирует условие индекса.

```sql
CREATE INDEX orders_pending_idx ON orders (created_at) WHERE status = 'pending';

SELECT id, created_at FROM orders WHERE status = 'pending' ORDER BY created_at LIMIT 50;
```

456 kB против 43 MB у полного индекса: меньше памяти и меньше работы при записи, потому что вставка строки с
`status = 'paid'` индекс не трогает. Применения: очередь необработанных записей, «живые» строки при soft delete
(`WHERE deleted_at IS NULL`), уникальность среди активных
(`CREATE UNIQUE INDEX ... ON users (email) WHERE deleted_at IS NULL`).

Ловушка: условие в запросе должно совпадать с условием индекса для планировщика. `WHERE status = $1` в prepared
statement с generic plan индекс `WHERE status = 'pending'` не использует — значение параметра на этапе
планирования неизвестно.

## Индекс по выражению

```sql
CREATE UNIQUE INDEX customers_email_lower_idx ON customers (lower(email));

SELECT id FROM customers WHERE lower(email) = 'user4242@example.com';
```

До индекса план был `Seq Scan` с `Filter: (lower(email) = ...)` и оценкой `rows=500` при одной подходящей строке;
после — `Index Scan` с `rows=1`. Второй эффект не менее важен: по выражению индекса `ANALYZE` собирает статистику,
и оценка числа строк становится верной. Выражение в запросе должно совпадать с выражением индекса, а функция —
быть `IMMUTABLE`. По этой причине `created_at::date` для `timestamptz` проиндексировать нельзя (результат зависит
от часового пояса сессии); вместо этого пишут диапазон `created_at >= ... AND created_at < ...` по обычному
индексу.

## Covering index (INCLUDE)

```sql
CREATE INDEX orders_customer_incl_idx ON orders (customer_id) INCLUDE (total);

SELECT sum(total) FROM orders WHERE customer_id = 4242;
```

```text
 Index Only Scan using orders_customer_incl_idx on orders (actual time=0.015..0.018 rows=19.00 loops=1)
   Index Cond: (customer_id = 4242)
   Heap Fetches: 0
```

Колонки из `INCLUDE` лежат только в листьях, в поиске и сортировке не участвуют, на уникальность не влияют:
`CREATE UNIQUE INDEX ... (email) INCLUDE (name)` уникален по `email`. Поддерживают `INCLUDE` B-tree, GiST и
SP-GiST; выражения включать нельзя; дедупликация B-tree при наличии `INCLUDE` отключается.

Выигрыш существует, только пока страницы таблицы помечены all-visible. После `UPDATE` тех же 19 строк тот же план
показал `Heap Fetches: 38` — за каждой версией пришлось идти в таблицу (см. [mvcc](../mvcc/index.md),
[vacuum](../vacuum/index.md)). На часто обновляемой таблице covering index даёт только рост размера.

## GIN

Инвертированный индекс: ключ — элемент составного значения (элемент массива, ключ или значение `jsonb`, лексема,
триграмма), значение — список строк. Отвечает на вопрос «в каких строках встречается элемент».

```sql
CREATE INDEX orders_attrs_gin ON orders USING gin (attrs jsonb_path_ops);

SELECT count(*) FROM orders WHERE attrs @> '{"tags": ["t49", "t3"]}';
```

Запрос нашёл 5714 строк из 2 млн за 10 ms через `Bitmap Index Scan`. Для `jsonb` есть два класса операторов:

- `jsonb_ops` (по умолчанию) — поддерживает `@>`, `?`, `?|`, `?&`, `@?`, `@@`; индексирует ключи и значения
  отдельно.
- `jsonb_path_ops` — только `@>`, `@?`, `@@`, зато индекс заметно меньше и поиск точнее.

Ни один из них не помогает условию `attrs ->> 'channel' = 'ios'`: на той же таблице план остался `Seq Scan`. Либо
переписывайте условие в `attrs @> '{"channel": "ios"}'`, либо делайте B-tree по выражению
`((attrs ->> 'channel'))`. Если поле нужно в каждом втором запросе, ему место в отдельной колонке.

Поиск подстроки — через расширение `pg_trgm`:

```sql
CREATE EXTENSION pg_trgm;
CREATE INDEX orders_comment_trgm ON orders USING gin (comment gin_trgm_ops);

SELECT id FROM orders WHERE comment ILIKE '%c4ca4238a0%';
```

2.7 ms на 2 млн строк, но индекс занял 191 MB при таблице в 301 MB. Строка поиска короче трёх символов триграмм
не даёт, и индекс для неё бесполезен.

Цена GIN — запись: одна строка порождает много ключей. Чтобы сгладить это, вставки сначала попадают в pending
list (`fastupdate`, включён по умолчанию; лимит `gin_pending_list_limit` — 4 MB) и переносятся в основную структуру
пачкой — при `VACUUM` или когда список переполнится, причём во втором случае платит запрос, которому не повезло.
Index Only Scan GIN не поддерживает, сортировку тоже.

## GiST

Каркас для индексов по «перекрывающимся» данным: диапазоны, геометрия (PostGIS), поиск ближайших
(`ORDER BY location <-> point '(101,456)' LIMIT 10`). Главное применение в обычном бэкенде — запрет пересечений:

```sql
CREATE EXTENSION btree_gist;
CREATE TABLE bookings (
    room_id int NOT NULL,
    during tstzrange NOT NULL,
    EXCLUDE USING gist (room_id WITH =, during WITH &&)
);
INSERT INTO bookings VALUES (1, '[2026-12-12 10:00, 2026-12-12 11:00)');
INSERT INTO bookings VALUES (1, '[2026-12-12 10:30, 2026-12-12 12:00)');
```

```text
ERROR:  conflicting key value violates exclusion constraint "bookings_room_id_during_excl"
```

База сама гарантирует, что интервалы одной комнаты не пересекаются — без блокировок в приложении и гонок.
`btree_gist` нужен, чтобы в GiST-индекс попала скалярная колонка `room_id`. Тот же индекс обслуживает запрос
`WHERE during && tstzrange(...)`. Классы операторов GiST для триграмм и полнотекста тоже существуют, но для этих
задач обычно берут GIN.

## BRIN

Хранит минимум и максимум значения на диапазон страниц (`pages_per_range`, по умолчанию 128 страниц, то есть
1 MB). Полезен ровно в одном случае: значение колонки коррелирует с физическим порядком строк — append-only
таблицы событий и логов с временем вставки.

```sql
CREATE INDEX orders_created_brin ON orders USING brin (created_at);

SELECT attname, correlation FROM pg_stats WHERE tablename = 'orders' AND attname = 'created_at';
```

```text
 Bitmap Heap Scan on orders (actual time=1.215..2.315 rows=2880.00 loops=1)
   Rows Removed by Index Recheck: 13801
   Heap Blocks: lossy=321
   ->  Bitmap Index Scan on orders_created_brin (actual time=0.035..0.035 rows=3210.00 loops=1)
```

Индекс в 32 kB указал на 321 страницу, в них перепроверено 16 681 строка ради 2880 нужных — BRIN всегда
«с потерями». При `correlation`, близкой к 1, это отличный обмен; при случайном порядке (у `customer_id` в этой
таблице корреляция −0.004) под условие подойдёт почти каждый диапазон страниц, и индекс бесполезен. `UPDATE` и
`DELETE` со вставкой на освободившееся место корреляцию портят. Новые диапазоны страниц попадают в индекс при
`VACUUM` либо сразу, если задать `WITH (autosummarize = on)` (по умолчанию выключено).

## Hash

Только `=`. Не умеет `UNIQUE`, несколько колонок, сортировку и Index Only Scan. Смысл появляется на длинных
значениях: в индексе лежит 4-байтный хеш, а не само значение — 64 MB против 113 MB у B-tree по тексту из
38 символов. Для коротких ключей (`int`, `uuid`) выигрыша нет, и B-tree остаётся правильным выбором.

```sql
CREATE INDEX orders_comment_hash ON orders USING hash (comment);

SELECT id FROM orders WHERE comment = 'order c4ca4238a0b923820dcc509a6f75849b';
```

## Создание и обслуживание

- На живой таблице — только `CREATE INDEX CONCURRENTLY`: обычный `CREATE INDEX` блокирует запись на всё время
  построения (см. [locks](../locks/index.md)). Конкурентное построение дольше (два прохода по таблице, ожидание
  открытых транзакций), не работает внутри транзакции и при сбое оставляет индекс `INVALID`, который запросами не
  используется, но замедляет запись. Его нужно удалить и создать заново либо выполнить
  `REINDEX INDEX CONCURRENTLY`.

```sql
SELECT indexrelid::regclass AS index_name, indrelid::regclass AS table_name
FROM pg_index
WHERE NOT indisvalid;
```

- Ход построения показывает `pg_stat_progress_create_index` — по строке на каждый backend, выполняющий
  `CREATE INDEX` или `REINDEX` (в том числе `CONCURRENTLY`):

```sql
SELECT p.pid, p.command, p.phase, p.relid::regclass AS table_name, p.index_relid::regclass AS index_name,
       round(100.0 * p.blocks_done / nullif(p.blocks_total, 0), 1) AS blocks_pct,
       round(100.0 * p.tuples_done / nullif(p.tuples_total, 0), 1) AS tuples_pct,
       p.lockers_done, p.lockers_total, p.current_locker_pid,
       now() - a.query_start AS running
FROM pg_stat_progress_create_index p
JOIN pg_stat_activity a ON a.pid = p.pid;
```

| Фаза | Что происходит | На что смотреть |
|---|---|---|
| `initializing` | подготовка, очень короткая | — |
| `waiting for writers before build` | `CONCURRENTLY`: ожидание транзакций, пишущих в таблицу | `current_locker_pid` |
| `building index` | построение; метод доступа сообщает свои подфазы | `blocks_done`/`blocks_total`, `tuples_*` |
| `waiting for writers before validation` | `CONCURRENTLY`: снова ожидание пишущих транзакций | `current_locker_pid` |
| `index validation: scanning index`, `sorting tuples`, `scanning table` | `CONCURRENTLY`: второй проход, добавление строк, появившихся за время построения | `blocks_*`, `tuples_*` |
| `waiting for old snapshots` | `CONCURRENTLY`: ожидание транзакций со старыми снимками | `current_locker_pid` |
| `waiting for readers before marking dead`, `before dropping` | `REINDEX CONCURRENTLY`: ожидание читателей старого индекса | `current_locker_pid` |

Если построение стоит в одной из фаз `waiting`, его держит чужая транзакция: `current_locker_pid` — её `pid`,
дальше `pg_stat_activity` и решение, ждать или завершать (см. [mvcc](../mvcc/index.md) про длинные транзакции).
В фазе `building index` метод доступа сам решает, что считать в `blocks_*` и `tuples_*`, поэтому процент по
блокам может стоять на месте, пока растёт `tuples_done`. На партиционированной таблице прогресс по партициям —
в `partitions_done`/`partitions_total`.

- На партиционированной таблице `CONCURRENTLY` не поддерживается: индекс строят конкурентно на каждой партиции,
  затем создают на родителе `CREATE INDEX ... ON ONLY` и присоединяют через `ALTER INDEX ... ATTACH PARTITION`.
- Параллельное построение есть у B-tree, GIN и BRIN; скорость зависит от `maintenance_work_mem`.
- Каждый индекс замедляет запись и лишает обновления шанса стать HOT, если обновляемая колонка проиндексирована
  (BRIN — исключение). Запрос для поиска неиспользуемых индексов — в [snippets](../snippets/index.md).
- Проверять результат нужно планом, а не фактом создания: [explain](../explain/index.md).

## Источники

- [Index Types](https://www.postgresql.org/docs/current/indexes-types.html)
- [Multicolumn Indexes](https://www.postgresql.org/docs/current/indexes-multicolumn.html)
- [Index-Only Scans and Covering Indexes](https://www.postgresql.org/docs/current/indexes-index-only-scans.html)
- [CREATE INDEX](https://www.postgresql.org/docs/current/sql-createindex.html)
- [Progress Reporting: CREATE INDEX](https://www.postgresql.org/docs/current/progress-reporting.html)
- [JSON Types: jsonb Indexing](https://www.postgresql.org/docs/current/datatype-json.html)
- [Heap-Only Tuples (HOT)](https://www.postgresql.org/docs/current/storage-hot.html)
- [gin_pending_list_limit](https://www.postgresql.org/docs/current/runtime-config-client.html)
