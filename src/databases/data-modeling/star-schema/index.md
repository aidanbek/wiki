# Star Schema

Модель для отчётов. В центре таблица фактов: что произошло и сколько. Вокруг — измерения: кто, что, где, когда. Порядок
проектирования по Кимбаллу: процесс → зерно → измерения → факты.

## Зерно

Зерно отвечает на вопрос «что означает одна строка». Его формулируют до колонок: «одна строка — одна позиция заказа».

- Берут самый подробный уровень. Из позиций можно получить заказы и дни, обратно — нельзя.
- Факты разного зерна в одну таблицу не кладут. Стоимость доставки относится к заказу; записанная в каждую позицию, она
  умножится на их число.

## Таблицы

```sql
CREATE TABLE dim_date (
    date_key int PRIMARY KEY,
    d date NOT NULL,
    year int NOT NULL,
    month int NOT NULL,
    is_weekend boolean NOT NULL
);

CREATE TABLE dim_product (
    product_key bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id bigint NOT NULL,
    name text NOT NULL,
    category text NOT NULL,
    department text NOT NULL,
    valid_from date NOT NULL,
    valid_to date NOT NULL DEFAULT '9999-12-31',
    is_current boolean NOT NULL DEFAULT true
);
CREATE UNIQUE INDEX dim_product_current ON dim_product (product_id) WHERE is_current;

CREATE TABLE fact_sales (
    date_key int NOT NULL,
    product_key bigint NOT NULL,
    order_id bigint NOT NULL,
    line_no int NOT NULL,
    qty int NOT NULL,
    amount bigint NOT NULL
);
```

Типичный отчёт — фильтр по измерению, сумма по факту:

```sql
SELECT p.department, d.month, sum(f.amount) AS amount
FROM fact_sales f
JOIN dim_product p USING (product_key)
JOIN dim_date d USING (date_key)
WHERE d.month BETWEEN 7 AND 9
GROUP BY p.department, d.month;
```

- `product_key` — суррогатный ключ измерения, `product_id` — ключ из рабочей базы. Они разные, потому что у одного товара
  может быть несколько строк.
- **Таблица дат** хранит то, что неудобно вычислять: праздники, финансовые периоды. Её ключ — осмысленный `20260805`.
- `order_id` без своего измерения остаётся в факте.
- Для неизвестного значения заводят строку «не указано», а не `NULL`: иначе `JOIN` потеряет продажи.

## Типы фактов

| Тип | Пример | Как считать |
|---|---|---|
| Аддитивный | сумма, количество | складывается по всем измерениям |
| Полуаддитивный | остаток, баланс | по счетам складывается, по времени — нет |
| Неаддитивный | маржа в процентах, средний чек | хранить числитель и знаменатель |

Остаток 150 вчера и 170 сегодня при сумме по времени даёт 320 — число без смысла. По времени берут последнее значение или
среднее.

## Медленно меняющиеся измерения

Товар перевели в другую категорию. Что показать в отчёте за прошлый месяц?

| Тип | Что делают | Прошлые продажи |
|---|---|---|
| 1 | перезаписывают | перейдут в новую категорию |
| 2 | закрывают строку и добавляют новую | останутся в старой |

Тип 2:

```sql
BEGIN;
UPDATE dim_product SET valid_to = '2026-07-01', is_current = false
WHERE product_id = 7 AND is_current;

INSERT INTO dim_product (product_id, name, category, department, valid_from)
SELECT product_id, name, 'Фильтры', department, '2026-07-01'
FROM dim_product
WHERE product_id = 7 AND valid_to = '2026-07-01';
COMMIT;
```

При загрузке факта выбирают версию, которая действовала **в момент продажи**:

```sql
INSERT INTO fact_sales
SELECT to_char(s.sold_at, 'YYYYMMDD')::int, p.product_key, s.order_id, s.line_no, s.qty, s.amount
FROM staging_sales s
JOIN dim_product p
  ON p.product_id = s.product_id
 AND s.sold_at::date >= p.valid_from
 AND s.sold_at::date < p.valid_to;
```

Если взять `is_current`, опоздавшие продажи попадут в новую категорию. Если нужен отчёт по сегодняшним категориям, факт
соединяют со своей строкой измерения, а её — с текущей по `product_id`.

Тип выбирают для каждого атрибута: опечатку в названии исправляют типом 1, категорию ведут типом 2. Атрибут, меняющийся
каждый день (цена, остаток), в измерение не кладут: это факт.

## Ошибки

| Ошибка | Последствие |
|---|---|
| Зерно не записано | суммы удваиваются после `JOIN` |
| Ключ из рабочей базы вместо суррогатного | историю не добавить |
| Обновление факта на месте | вчерашний отчёт изменился; исправляют корректирующей строкой |
| Нет контроля загрузки | повторный запуск удваивает продажи; сверяют сумму с источником |

## Проверка примеров

PostgreSQL 19, 3 млн фактов и 50 тысяч товаров: отчёт, тип 2, выбор версии по дате, полуаддитивный факт. Загрузка из
`staging_sales` проверена на двух строках, до и после смены категории.

## См. также

- [Snowflake](../snowflake-schema/index.md), [OLTP vs OLAP](../oltp-vs-olap/index.md).

## Источники

- [Kimball: Grain](https://www.kimballgroup.com/data-warehouse-business-intelligence-resources/kimball-techniques/dimensional-modeling-techniques/grain/)
- [Kimball: Additive, Semi-Additive, Non-Additive Facts](https://www.kimballgroup.com/data-warehouse-business-intelligence-resources/kimball-techniques/dimensional-modeling-techniques/additive-semi-additive-non-additive-fact/)
- [Kimball: Type 2](https://www.kimballgroup.com/data-warehouse-business-intelligence-resources/kimball-techniques/dimensional-modeling-techniques/type-2/)
- [Kimball: Calendar Date Dimension](https://www.kimballgroup.com/data-warehouse-business-intelligence-resources/kimball-techniques/dimensional-modeling-techniques/calendar-date-dimension/)
