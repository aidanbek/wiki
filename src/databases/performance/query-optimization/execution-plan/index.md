# Execution Plan

План показывает, как БД собирается выполнить запрос: какие сканы, какие алгоритмы JOIN, в каком порядке. Главный
инструмент диагностики медленных запросов.

## EXPLAIN / EXPLAIN ANALYZE

- `EXPLAIN` — оценочный план (cost, rows estimate).
- `EXPLAIN ANALYZE` — реальное выполнение с фактическими временами и количеством строк (loops; buffers — с опцией
  `BUFFERS`, с PostgreSQL 18 выводятся по умолчанию).

## Ключевые операции

- Seq Scan (полный скан — плохо на больших таблицах), Index Scan / Index Only Scan, Bitmap Scan.
- JOIN-алгоритмы: Nested Loop (мало строк), Hash Join (равенство, большие наборы), Merge Join (отсортированные входы).
- Seq Scan сам по себе не ошибка: когда запросу нужна заметная доля таблицы или таблица мала, последовательное
  чтение дешевле индексного. Признак проблемы — не имя узла, а `Rows Removed by Filter`, на порядки превышающее
  число возвращённых строк (см. [таблицу узлов](../../../relational/postgres/explain/index.md#Узлы-и-на-что-в-них-смотреть)).
- Memoize (PostgreSQL 14+) — кэш результатов внутренней стороны Nested Loop по значению параметра; разбор полей
  `Hits`/`Misses`/`Evictions` — в [PostgreSQL: EXPLAIN](../../../relational/postgres/explain/index.md#memoize).

## На что смотреть

- Большое расхождение estimate vs actual rows → устаревшая статистика (ANALYZE/autovacuum), коррелированные колонки
  (`CREATE STATISTICS`), выражения/функции в условиях, малый `default_statistics_target`, перекос данных.
- Неожиданный Seq Scan, дорогие сорты, спиллы на диск, высокие loops в Nested Loop (см. [query-analysis](../query-analysis/index.md)).

## См. также

- [PostgreSQL: EXPLAIN](../../../relational/postgres/explain/index.md) — разбор реальных планов по строкам и
  причины плохих планов.
