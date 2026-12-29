# Normalization

Каждый факт хранится в одном месте. Тогда его нельзя изменить наполовину.

## Что ломается без неё

| order_id | product_id | product_name | seller | seller_phone | qty |
|---|---|---|---|---|---|
| 1 | 10 | Фильтр | АвтоМаг | 111 | 2 |
| 2 | 10 | Фильтр | АвтоМаг | 111 | 1 |
| 2 | 11 | Свеча | АвтоМаг | 111 | 4 |

- **Обновление.** Телефон поменяли в заказе 1. Теперь у продавца два телефона, и неизвестно, какой верный.
- **Удаление.** Удалили свечу из заказа 2 — из базы пропал сам товар.
- **Вставка.** Нового продавца не записать, пока у него нет заказа.

## Нормальные формы на этом примере

Ключ таблицы — `(order_id, product_id)`.

| Форма | Требование | Нарушение | Исправление |
|---|---|---|---|
| 1NF | одно значение в ячейке | `phones = '111, 222'` | таблица телефонов |
| 2NF | колонка зависит от всего ключа | `product_name` зависит только от `product_id` | таблица `products` |
| 3NF | колонка не зависит от другой неключевой | `seller_phone` зависит от `seller` | таблица `sellers` |
| BCNF | любая зависимость — от ключа | в `(товар, склад, кладовщик)` кладовщик работает на одном складе | вынести `кладовщик → склад` |

Результат: `products(id, name, seller_id)`, `sellers(id, name, phone)`, `order_items(order_id, product_id, qty)`.

Простая проверка: для каждой колонки спросить «про что этот факт?». Телефон — про продавца, значит, ему место у продавца.

Массив или JSONB не всегда нарушает 1NF по смыслу. Если значение читают и пишут целиком, это одно значение. Если по элементам
ищут и ссылаются на них — нужна таблица.

## Это не дубль

Цена в строке заказа повторяет цену товара только в первый день. Это другой факт: «за сколько продали». То же с адресом
доставки и названием товара в чеке. Их **обязательно** копируют, иначе старый заказ изменится вместе с карточкой.

## Денормализация

Копия того же факта ради скорости чтения. Оправдана, когда:

1. Измерено, что запрос медленный, и [индекс](../../relational/postgres/explain/index.md) не помог.
2. Читают намного чаще, чем меняют.
3. Известно, кто обновляет копию и насколько она может отстать.
4. Есть сверка.

| Способ | Отставание | Цена |
|---|---|---|
| Генерируемая колонка | нет | только из колонок той же строки |
| Триггер | нет | запись ждёт блокировку строки-счётчика |
| Код в той же транзакции | нет | массовые запросы и скрипты обходят |
| Событие и обработчик | секунды | повторы, порядок |
| [Материализованное представление](../../performance/caching/materialized-views/index.md) | до обновления | пересчёт целиком |

### Счётчик триггером

```sql
CREATE FUNCTION offers_count_sync() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        UPDATE sellers s SET offers_count = s.offers_count + n.c
        FROM (SELECT seller_id, count(*) AS c FROM new_rows GROUP BY seller_id) n
        WHERE s.id = n.seller_id;
    ELSE
        UPDATE sellers s SET offers_count = s.offers_count - n.c
        FROM (SELECT seller_id, count(*) AS c FROM old_rows GROUP BY seller_id) n
        WHERE s.id = n.seller_id;
    END IF;
    RETURN NULL;
END $$;

CREATE TRIGGER offers_count_ins AFTER INSERT ON offers
    REFERENCING NEW TABLE AS new_rows
    FOR EACH STATEMENT EXECUTE FUNCTION offers_count_sync();
CREATE TRIGGER offers_count_del AFTER DELETE ON offers
    REFERENCING OLD TABLE AS old_rows
    FOR EACH STATEMENT EXECUTE FUNCTION offers_count_sync();
```

- Триггер на оператор обновляет счётчик один раз на 1000 вставленных строк, а не тысячу.
- Смена `seller_id` и `TRUNCATE` здесь не обработаны.
- Все вставки одного продавца встают в очередь за его строкой. Для очень горячих счётчиков пишут приращения отдельными
  строками и складывают их в фоне.

Сверка:

```sql
SELECT s.id, s.offers_count, count(o.id) AS real
FROM sellers s
LEFT JOIN offers o ON o.seller_id = s.id
GROUP BY s.id
HAVING s.offers_count <> count(o.id);
```

## Проверка примеров

Аномалии, триггер и сверка — PostgreSQL 17.

## См. также

- [OLTP-моделирование](../../data-modeling/oltp/index.md), [Star schema](../../data-modeling/star-schema/index.md).
