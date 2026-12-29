# SQL Fundamentals

Конструкции, которые заменяют код в приложении, и места, где SQL возвращает не то, что ждут. Примеры — PostgreSQL.

## NULL

`NULL` значит «неизвестно», поэтому сравнение с ним даёт не `true` и не `false`, а `NULL`. `WHERE` пропускает только `true`.

В таблице `orders` пять строк, у одной `customer_id` пустой:

| Выражение | Результат |
|---|---|
| `NULL = NULL` | `NULL` |
| `WHERE customer_id <> 1` | 2 строки: пустая потерялась |
| `WHERE customer_id IS DISTINCT FROM 1` | 3 строки |
| `count(*)` и `count(customer_id)` | 5 и 4 |
| `avg(customer_id)` | считает по четырём |

### `NOT IN`

```sql
SELECT id FROM customers WHERE id NOT IN (SELECT customer_id FROM orders);
```

Вернёт **ноль** строк, если в подзапросе есть хоть один `NULL`. Правильно:

```sql
SELECT id FROM customers c
WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.customer_id = c.id);
```

## Условие в `ON` и в `WHERE`

```sql
SELECT c.id, o.total
FROM customers c
LEFT JOIN orders o ON o.customer_id = c.id AND o.total > 150;
```

Вернёт всех клиентов. Если перенести `o.total > 150` в `WHERE`, клиенты без заказов исчезнут: `LEFT JOIN` превратится в
обычный.

Соединение с двумя таблицами «ко многим» умножает строки: 3 заказа и 2 адреса дают 6 строк, и сумма удваивается. Сначала
агрегируют, потом соединяют.

## Порядок выполнения

`FROM` → `WHERE` → `GROUP BY` → `HAVING` → оконные функции → `SELECT` → `DISTINCT` → `ORDER BY` → `LIMIT`.

- Псевдоним из `SELECT` недоступен в `WHERE`.
- По результату оконной функции фильтруют снаружи, в подзапросе.
- Без `ORDER BY` порядок не определён, даже если «всегда был по `id`».

## Оконные функции

Считают по группе, но строки не сворачивают.

```sql
SELECT id, customer_id, total,
       row_number() OVER w AS rn,
       sum(total) OVER w AS running,
       lag(total) OVER w AS prev
FROM orders
WINDOW w AS (PARTITION BY customer_id ORDER BY created_at);
```

Ловушка — рамка по умолчанию. `sum(total) OVER (ORDER BY total)` считает строки с равным `total` одной группой:

| total | по умолчанию | `ROWS UNBOUNDED PRECEDING` |
|---|---|---|
| 100 | 150 | 150 |
| 200 | **550** | 350 |
| 200 | 550 | 550 |

Для нарастающего итога пишут `ROWS` или сортируют по уникальному набору.

## Последняя запись на группу

```sql
SELECT DISTINCT ON (customer_id) customer_id, id
FROM orders
ORDER BY customer_id, created_at DESC;

SELECT c.id, last.id AS order_id, last.total
FROM customers c
LEFT JOIN LATERAL (
    SELECT id, total FROM orders o
    WHERE o.customer_id = c.id
    ORDER BY created_at DESC
    LIMIT 1
) last ON true;
```

| | Когда |
|---|---|
| `DISTINCT ON` | коротко; читает все заказы |
| `LATERAL` | мало клиентов, много заказов, есть индекс `(customer_id, created_at)`; легко взять три последних |

`LATERAL` выполняет подзапрос для каждой строки слева. Это замена N+1 одним запросом.

## Деревья: рекурсивный CTE

```sql
WITH RECURSIVE tree AS (
    SELECT id, name, 1 AS depth, name AS path
    FROM categories WHERE id = 1
    UNION ALL
    SELECT c.id, c.name, t.depth + 1, t.path || ' / ' || c.name
    FROM categories c
    JOIN tree t ON c.parent_id = t.id
)
SELECT id, depth, path FROM tree ORDER BY path;
```

```text
  4 |     4 | Каталог / Двигатель / Фильтры / Масляные
```

Если в данных цикл, запрос не остановится. С PostgreSQL 14 его ловит `CYCLE id SET is_cycle USING route` после скобки CTE.

## CTE и производительность

С PostgreSQL 12 CTE, использованный один раз, встраивается в запрос. Раньше он всегда вычислялся целиком.

| На 300 тысячах строк, `WHERE id = 5` снаружи | Время |
|---|---|
| обычный CTE | 0,03 мс, индекс |
| `AS MATERIALIZED` | 27 мс, вся таблица |

`MATERIALIZED` полезен, когда нужно посчитать дорогое один раз или оградить от плохого плана.

## Вставка или обновление

```sql
INSERT INTO stock (sku, qty)
VALUES ('a', 7), ('c', 1)
ON CONFLICT (sku) DO UPDATE SET qty = stock.qty + excluded.qty
RETURNING sku, qty;
```

- Нужен уникальный индекс по `sku`.
- `DO NOTHING` не возвращает существующую строку: `RETURNING` будет пустым.
- Один ключ дважды в одном запросе — ошибка `cannot affect row a second time`. Дубли убирают заранее.
- Выражение атомарно. «Проверить, потом вставить» двумя запросами — гонка.

## Условные агрегаты

```sql
SELECT count(*) FILTER (WHERE status = 'paid') AS paid,
       count(*) FILTER (WHERE status = 'cancelled') AS cancelled,
       count(*) AS total
FROM orders;
```

Один проход вместо трёх запросов.

## Проверка примеров

PostgreSQL 17. `LATERAL` и `DISTINCT ON` по скорости не сравнивались.

## См. также

- [EXPLAIN](../postgres/explain/index.md), [Типы индексов](../postgres/index-types/index.md).
- [Query optimization](../../performance/query-optimization/index.md) — пагинация без `OFFSET`.

## Источники

- [PostgreSQL: WITH Queries](https://www.postgresql.org/docs/current/queries-with.html)
- [PostgreSQL: Window Functions](https://www.postgresql.org/docs/current/tutorial-window.html)
- [PostgreSQL: INSERT](https://www.postgresql.org/docs/current/sql-insert.html)
