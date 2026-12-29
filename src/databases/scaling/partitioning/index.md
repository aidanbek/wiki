# Partitioning

Большая таблица делится на части внутри одной базы. Для запроса это по-прежнему одна таблица.

Главная польза — не скорость чтения, а обслуживание: старый месяц удаляется за миллисекунды, vacuum и индексы работают с
частью данных. Точечный запрос по индексу партиции не ускорят.

## Когда нужно

| Подходит | Не подходит |
|---|---|
| Данные удаляют или архивируют по времени | таблица просто большая |
| Почти все запросы содержат ключ партиционирования | запросы идут по `id` без даты |
| Vacuum и построение индекса не укладываются в окно | медленный запрос из-за плохого индекса |

Ориентир из документации PostgreSQL: таблица больше оперативной памяти сервера.

## Создание

```sql
CREATE TABLE events (
    id bigint GENERATED ALWAYS AS IDENTITY,
    created_at timestamptz NOT NULL,
    kind text NOT NULL,
    PRIMARY KEY (id, created_at)
) PARTITION BY RANGE (created_at);

CREATE TABLE events_2026_12 PARTITION OF events
    FOR VALUES FROM ('2026-12-01') TO ('2027-01-01');
```

| Стратегия | Для чего |
|---|---|
| `RANGE` | время, архив |
| `LIST` | небольшой постоянный набор: страна, тип |
| `HASH` | равномерно разделить, когда удалять по частям не нужно |

Верхняя граница не входит в диапазон. Строка без подходящей партиции — ошибка `no partition of relation found for row`.

## Ограничения, которые узнают поздно

**Первичный ключ обязан включать ключ партиционирования.** `PRIMARY KEY (id)` даст ошибку
`must include all partitioning columns`. Глобальных индексов нет, поэтому уникальность `id` на всю таблицу база не
проверяет. Последствия:

- `UNIQUE (order_number)` невозможен: нужна отдельная таблица номеров.
- Внешний ключ на такую таблицу должен содержать и дату.
- `ON CONFLICT (id)` не работает, только `(id, created_at)`.

**Запрос без ключа читает все партиции.** `WHERE id = 5` проверит индекс каждой. Замер планирования и выполнения на пустых
партициях:

| Партиций | Планирование | Выполнение |
|---|---|---|
| 12 | 0,08 мс | 0,03 мс |
| 120 | 1,7 мс | 0,4 мс |
| 1000 | 16 мс | 6,8 мс |
| 1000, ключ в `WHERE` | 0,16 мс | 0,03 мс |

Дневные партиции за три года — это больше тысячи. Начинают с месячных.

## Индекс без остановки записи

`CREATE INDEX CONCURRENTLY` на партиционированной таблице не поддерживается. Обход:

```sql
CREATE INDEX events_kind ON ONLY events (kind);

CREATE INDEX CONCURRENTLY events_2026_12_kind ON events_2026_12 (kind);

ALTER INDEX events_kind ATTACH PARTITION events_2026_12_kind;
```

Общий индекс остаётся невалидным, пока не присоединены индексы всех партиций. Новые партиции получат его сами.

## Добавление и удаление партиций

`CREATE TABLE ... PARTITION OF` берёт `ACCESS EXCLUSIVE` на всю таблицу. `ATTACH` берёт только `SHARE UPDATE EXCLUSIVE`:

```sql
CREATE TABLE events_2027_01 (LIKE events INCLUDING DEFAULTS INCLUDING CONSTRAINTS);

ALTER TABLE events_2027_01 ADD CONSTRAINT events_2027_01_range
    CHECK (created_at >= '2027-01-01' AND created_at < '2027-02-01');

ALTER TABLE events ATTACH PARTITION events_2027_01
    FOR VALUES FROM ('2027-01-01') TO ('2027-02-01');

ALTER TABLE events_2027_01 DROP CONSTRAINT events_2027_01_range;
```

Без `CHECK` таблица сканируется при присоединении. Для пустой это неважно, для заполненной — важно.

Удаление старого месяца:

```sql
ALTER TABLE events DETACH PARTITION events_2026_11 CONCURRENTLY;
DROP TABLE events_2026_11;
```

`CONCURRENTLY` есть с PostgreSQL 14 и не работает в транзакции.

### Партиция по умолчанию

`DEFAULT` ловит строки, для которых партиции нет. Удобно, но дорого:

- Новую партицию нельзя создать, если её строки уже лежат в `DEFAULT`: ошибка
  `updated partition constraint for default partition would be violated by some row`.
- `ATTACH` сканирует `DEFAULT` под `ACCESS EXCLUSIVE`. С миллионом строк в ней присоединение заняло 54 мс вместо доли
  миллисекунды, и время растёт с объёмом.
- `DETACH ... CONCURRENTLY` запрещён, пока она существует.

Если она есть, алерт ставят на любую строку в ней. Если нет — на число созданных наперёд партиций.

## Кто создаёт партиции

- **pg_partman**: расширение, создаёт партиции наперёд и удаляет старые по сроку хранения; есть фоновый процесс. Нужны права
  на установку.
- **Команда по расписанию** в приложении: `CREATE TABLE IF NOT EXISTS` на три месяца вперёд.

Не создали вовремя — в полночь первого числа запись остановится. Поэтому запас измеряют и проверяют алертом.

## Перевод существующей таблицы

Таблицу нельзя сделать партиционированной на месте, но можно присоединить целиком как первую партицию:

```sql
ALTER TABLE events ADD CONSTRAINT events_range
    CHECK (created_at >= '2026-01-01' AND created_at < '2027-01-01') NOT VALID;
ALTER TABLE events VALIDATE CONSTRAINT events_range;
CREATE UNIQUE INDEX CONCURRENTLY events_uk ON events (id, created_at);
```

Затем одна транзакция:

```sql
BEGIN;
SET LOCAL lock_timeout = '3s';
ALTER TABLE events RENAME TO events_p0;
ALTER TABLE events_p0 DROP CONSTRAINT events_pkey;
ALTER TABLE events_p0 ADD CONSTRAINT events_p0_pkey PRIMARY KEY USING INDEX events_uk;
ALTER TABLE events_p0 ALTER COLUMN id DROP IDENTITY;
CREATE TABLE events (LIKE events_p0 INCLUDING DEFAULTS, PRIMARY KEY (id, created_at))
    PARTITION BY RANGE (created_at);
ALTER TABLE events ATTACH PARTITION events_p0 FOR VALUES FROM ('2026-01-01') TO ('2027-01-01');
CREATE TABLE events_2027_01 PARTITION OF events FOR VALUES FROM ('2027-01-01') TO ('2027-02-01');
ALTER TABLE events ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY;
SELECT setval(pg_get_serial_sequence('events', 'id'), (SELECT max(id) FROM events));
COMMIT;
```

- На 1 млн строк вся транзакция заняла около 15 мс: `CHECK` избавил от сканирования, готовый индекс — от построения.
- Без строки `PRIMARY KEY USING INDEX` новый первичный ключ строится заново под блокировкой: на том же объёме это 0,2 с, на
  сотнях миллионов строк — минуты простоя.
- `IDENTITY` снимают до присоединения, иначе ошибка `table being attached contains an identity column`.
- Верхнюю границу первой партиции ставят в будущем, иначе текущие вставки не попадут никуда.
- `LIKE` не копирует триггеры, внешние ключи и права. Их создают в той же транзакции.
- Старый объём уйдёт, когда первую партицию удалят целиком. Если ждать нельзя, строки переносят пачками.

## Проверка примеров

PostgreSQL 19: все команды и ошибки, 1–2 млн строк. Замер планирования — один прогон. pg_partman не запускался.

## См. также

- [Sharding](../sharding/index.md) — деление между серверами.
- [Zero-downtime migrations](../../migrations/zero-downtime/index.md).
- [Типы индексов](../../relational/postgres/index-types/index.md) — BRIN как более дешёвая замена для журналов.

## Источники

- [PostgreSQL: Table Partitioning](https://www.postgresql.org/docs/current/ddl-partitioning.html)
- [pg_partman](https://github.com/pgpartman/pg_partman)
