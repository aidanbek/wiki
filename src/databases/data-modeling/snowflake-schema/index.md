# Snowflake Schema

[Star schema](../star-schema/index.md), в которой измерение разбито на связанные таблицы: товар → категория → отдел.

```sql
CREATE TABLE dim_department (
    department_key int PRIMARY KEY,
    department text NOT NULL
);
CREATE TABLE dim_category (
    category_key int PRIMARY KEY,
    category text NOT NULL,
    department_key int NOT NULL REFERENCES dim_department
);
CREATE TABLE dim_product (
    product_key bigint PRIMARY KEY,
    name text NOT NULL,
    category_key int NOT NULL REFERENCES dim_category
);
```

Тот же отчёт требует ещё двух соединений:

```sql
SELECT dp.department, d.month, sum(f.amount) AS amount
FROM fact_sales f
JOIN dim_product p USING (product_key)
JOIN dim_category c USING (category_key)
JOIN dim_department dp USING (department_key)
JOIN dim_date d USING (date_key)
WHERE d.month BETWEEN 7 AND 9
GROUP BY dp.department, d.month;
```

## Сколько это экономит

3 млн фактов, 50 тысяч товаров, 200 категорий, PostgreSQL 19:

| | Star | Snowflake |
|---|---|---|
| Измерение товара | 6,0 МБ | 4,7 МБ вместе с категориями и отделами |
| Таблица фактов | 195 МБ | 195 МБ |
| Время отчёта | 279 мс | 270 мс |

- Экономия — меньше процента от общего объёма: почти всё место занимают факты.
- Скорость одинакова в пределах шума: лишние таблицы крошечные. Довод «снежинка медленнее» зависит от движка и размера
  измерений.
- Остаётся удобство: пять таблиц вместо трёх в каждом запросе. Поэтому Кимбалл советует снежинку избегать.

## Когда оправдана

- Уровень иерархии нужен сам по себе: план продаж задан по категориям, и факт плана ссылается на категорию.
- Измерение огромное — десятки миллионов строк — и тяжёлые атрибуты нужны редко.
- Иерархию ведёт отдельная система и обновляет её целиком.

Компромисс: хранить нормализованно, а аналитикам отдать представление, которое собирает плоское измерение.

С историей сложнее: если отдел категории изменился и нужен [тип 2](../star-schema/index.md), новые версии появляются на
каждом уровне ниже.

## Проверка примеров

Замер — один прогон с данными в памяти, на таблицах той же структуры с другими именами.

## Источники

- [Kimball: Snowflaked Dimensions](https://www.kimballgroup.com/data-warehouse-business-intelligence-resources/kimball-techniques/dimensional-modeling-techniques/snowflake-dimension/)
