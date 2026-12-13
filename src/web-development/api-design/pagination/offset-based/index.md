# Offset-based Pagination (и Page-based)

Клиент указывает, сколько строк пропустить и сколько вернуть: `?offset=40&limit=20`. Page-based — та же схема с
номером страницы: `?page=3&per_page=20`, где `offset = (page − 1) × per_page`. Способ прост и даёт переход на любую
страницу; платить приходится на глубоких страницах и при изменении данных во время листания. Сравнение с курсорами
и стоимость общего количества — в [общей странице о пагинации](../index.md).

## Механика

```sql
SELECT id, name, price_amount
FROM products
WHERE category_id = $1
ORDER BY created_at DESC, id DESC
LIMIT 20 OFFSET 40;
```

Уникальное окончание сортировки (`id`) нужно и здесь: без него строки с одинаковым `created_at` могут оказаться на
двух страницах сразу или ни на одной.

## Почему глубокие страницы медленные

`OFFSET` не умеет перейти к нужной строке: база вычисляет все пропускаемые строки и отбрасывает их. Запрос с
`OFFSET 100000 LIMIT 20` читает 100 020 строк. С индексом под сортировку это проход по индексу и обращения к
таблице за каждой строкой; без индекса — сортировка всей выборки на каждый запрос. Время растёт линейно с номером
страницы.

Что с этим делают:

- **Ограничивают глубину.** Максимум страниц или смещения (например, `offset + limit ≤ 10 000`), запрос глубже —
  422 с предложением уточнить фильтр. Пользователь до сотой страницы не доходит, туда ходят парсеры.
- **Отложенное соединение.** Сначала по индексу выбирают только идентификаторы страницы, потом по ним строки:

```sql
SELECT p.id, p.name, p.price_amount, p.description
FROM products AS p
JOIN (
    SELECT id
    FROM products
    WHERE category_id = $1
    ORDER BY created_at DESC, id DESC
    LIMIT 20 OFFSET 100000
) AS page USING (id)
ORDER BY p.created_at DESC, p.id DESC;
```

  Подзапрос может выполниться как index-only scan по индексу `(category_id, created_at DESC, id DESC)` и не читать
  широкие строки таблицы для отбрасываемых позиций. Рост остаётся линейным, но с меньшим коэффициентом.
- **Переходят на [курсор](../cursor-based/index.md)** там, где переход на страницу N не нужен.

## Нестабильность при изменениях

Смещение считается от начала набора в момент запроса. Пока клиент читает вторую страницу, в начало списка
добавились три товара: последние три строки второй страницы сдвинулись на третью и придут ещё раз. При удалении —
наоборот, три строки будут пропущены. Для интерфейса со списком это терпимо; для выгрузки интегратором — потеря
данных, и там offset не используют.

## Формат ответа в Laravel

`paginate()` выполняет два запроса — `COUNT(*)` и страницу — и сериализуется так:

```json
{
  "total": 50,
  "per_page": 15,
  "current_page": 1,
  "last_page": 4,
  "first_page_url": "https://api.example.kz/v1/products?page=1",
  "last_page_url": "https://api.example.kz/v1/products?page=4",
  "next_page_url": "https://api.example.kz/v1/products?page=2",
  "prev_page_url": null,
  "path": "https://api.example.kz/v1/products",
  "from": 1,
  "to": 15,
  "data": []
}
```

```php
<?php

use App\Http\Resources\V1\ProductResource;
use App\Models\Product;

$perPage = min((int) $request->integer('per_page', 20), 100);

$products = Product::query()
    ->where('category_id', $categoryId)
    ->orderByDesc('created_at')
    ->orderByDesc('id')
    ->paginate($perPage)
    ->withQueryString();

return ProductResource::collection($products);
```

- Параметр номера страницы по умолчанию — `page`. Размер страницы из запроса ограничивают сами: `paginate` примет
  любое число.
- `simplePaginate()` не считает общее количество и отдаёт только ссылки «далее» и «назад» — вариант для списков,
  где `total` не показывается.
- Ресурсная коллекция оборачивает пагинатор в `data`, `links` и `meta`.

## Когда использовать

| Подходит | Не подходит |
| --- | --- |
| Админки и кабинеты с номерами страниц | Ленты и бесконечная прокрутка |
| Наборы до десятков тысяч строк после фильтра | Выгрузка коллекции целиком |
| Поисковая выдача в пределах лимита движка | Списки, которые быстро пополняются |

Выбор между `offset/limit` и `page/per_page` — вопрос удобства клиента: номера страниц естественны для интерфейса,
смещение — для программного обхода. Оба варианта в одном эндпоинте не поддерживают.

## См. также

- [Pagination](../index.md), [Cursor-based](../cursor-based/index.md)
- [Фасеты и пагинация в Elasticsearch](../../../../databases/nosql/search/elasticsearch/facets-and-pagination/index.md) —
  предел `from + size`.
- [EXPLAIN в PostgreSQL](../../../../databases/relational/postgres/explain/index.md)

## Источники

- [PostgreSQL: LIMIT and OFFSET](https://www.postgresql.org/docs/current/queries-limit.html)
- [Laravel 13.x: Database — Pagination](https://laravel.com/docs/13.x/pagination)
