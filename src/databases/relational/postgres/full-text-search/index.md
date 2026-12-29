# Полнотекстовый и нечёткий поиск в PostgreSQL

Два разных инструмента. `tsvector` ищет слова с учётом словоформ, `pg_trgm` — похожие строки и подстроки. Когда их хватает, а
когда нужен отдельный движок, разобрано в
[Elasticsearch](../../../nosql/search/elasticsearch/queries-and-relevance/index.md).

| Запрос | Инструмент |
|---|---|
| «фильтра масляного» найти «Масляный фильтр» | `tsvector` |
| «амартизатор» найти «Амортизатор» | `pg_trgm` |
| часть артикула `7575` в `W75/75` | `pg_trgm` или отдельная колонка |
| точный артикул | B-tree по нормализованной колонке |

## Как текст превращается в лексемы

```sql
SELECT to_tsvector('russian', 'Масляные фильтры для Toyota Camry');
```

| Конфигурация | Результат |
|---|---|
| `russian` | `'camri':5 'toyota':4 'маслян':1 'фильтр':2` |
| `simple` | `'camry':5 'toyota':4 'для':3 'масляные':1 'фильтры':2` |

`russian` отбрасывает стоп-слова и режет окончания, латиницу обрабатывает английским словарём. `simple` только приводит к
нижнему регистру: подходит для имён и кодов.

Конфигурацию всегда указывают явно. `to_tsvector(title)` берёт её из настроек сеанса, поэтому результат зависит от сервера, и
такое выражение нельзя индексировать.

Запрос пользователя разбирает `websearch_to_tsquery`: понимает кавычки и минус, не падает на любом вводе.

```text
websearch_to_tsquery('russian', '"масляный фильтр" -mann')
'маслян' <-> 'фильтр' & !'mann'
```

`ts_debug` показывает, каким словарём обработано каждое слово. С него начинают, когда поиск «не находит».

## Таблица и индекс

```sql
CREATE TABLE products (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    title text NOT NULL,
    search tsvector GENERATED ALWAYS AS (to_tsvector('russian', title)) STORED
);
CREATE INDEX products_search ON products USING gin (search);

SELECT id, title
FROM products
WHERE search @@ websearch_to_tsquery('russian', 'фильтра toyota')
ORDER BY ts_rank(search, websearch_to_tsquery('russian', 'фильтра toyota')) DESC
LIMIT 10;
```

На 200 тысячах строк запрос нашёл 10 000 совпадений и занял 11 мс. Индекс нашёл их быстро, но `ts_rank` читает каждую
найденную строку, поэтому время растёт с числом совпадений, а не с `LIMIT`. Частое слово на миллионах строк будет медленным.

Поиск по началу слова: `to_tsquery('russian', 'амортиз:*')`.

## Камри и Camry

«Камри» даёт лексему `камр`, «Camry» — `camri`. Они не совпадут никогда: транслитерации в словарях нет. Нужны синонимы.

Файл `$SHAREDIR/tsearch_data/parts.syn`:

```text
камри camri
тойота toyota
```

```sql
CREATE EXTENSION IF NOT EXISTS unaccent;

CREATE TEXT SEARCH DICTIONARY parts_brand (TEMPLATE = synonym, SYNONYMS = parts);
CREATE TEXT SEARCH CONFIGURATION parts (COPY = russian);
ALTER TEXT SEARCH CONFIGURATION parts
    ALTER MAPPING FOR word, hword, hword_part WITH parts_brand, unaccent, russian_stem;
```

Теперь «фильтры тойота камри» находит «Масляный фильтр Toyota Camry».

- Справа пишут готовую лексему (`camri`), а не слово: дальше словарь её не обрабатывает.
- `unaccent` превращает «ё» в «е». Стандартный `russian` уже делает это в части слов сам.
- Файл лежит на сервере, и в управляемой базе его может быть не положить. Тогда синонимы подставляет приложение до запроса.
- После правки словаря старые `tsvector` остаются прежними: колонку пересчитывают.

## Артикулы

`90915-YZZE1` распадается на `90915` и `yzze1`, а `W712/75` становится «файлом» `w712/75`. Клиент введёт `w71275` и ничего
не найдёт. Поэтому артикул в полнотекст не кладут, а нормализуют отдельно:

```sql
ALTER TABLE products ADD COLUMN sku_norm text
    GENERATED ALWAYS AS (upper(regexp_replace(sku, '[^A-Za-z0-9]', '', 'g'))) STORED;
CREATE INDEX products_sku_norm ON products (sku_norm text_pattern_ops);
```

Ввод пользователя нормализуют так же. `text_pattern_ops` нужен для поиска по началу: `LIKE 'W712%'`.

## Опечатки: `pg_trgm`

Строка делится на тройки символов, похожесть — доля общих троек.

| Сравнение | Функция | Значение |
|---|---|---|
| «фильтр масляный» и «филтр маслянный» | `similarity` | 0,60 |
| «тойота» и «тоёта» | `similarity` | 0,30 |
| «камри» и «фильтр масляный тойота камри 2018» | `similarity` | 0,18 |
| то же | `word_similarity` | 1,00 |
| «амартизатор» и «Амортизатор передний» | `word_similarity` | 0,60 |

- Короткий запрос в длинном названии ищут через `word_similarity` и оператор `<%`. Обычная похожесть штрафует за длину.
- Одна ошибка в коротком слове отнимает много троек. Порог приходится снижать, и появляется мусор.
- Пороги по умолчанию: 0,3 для `%` и 0,6 для `<%`. Меняют через `SET LOCAL pg_trgm.word_similarity_threshold`.

```sql
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE INDEX products_title_trgm ON products USING gist (title gist_trgm_ops);

SELECT id, title FROM products ORDER BY title <-> 'фильтр маслянный toyota' LIMIT 5;
```

| Индекс | Размер на 45 МБ таблицы | Умеет |
|---|---|---|
| GIN | 51 МБ | `%`, `<%`, `LIKE '%...%'`, быстрее на чтение |
| GiST | 62 МБ | то же и сортировку по близости `<->` |

Сортировка по близости заняла 45 мс на 200 тысячах строк, нечёткий поиск по слишком общему слову — 480 мс. Это инструмент для
запасного прохода, а не для каждого запроса.

## Порядок поиска

1. Похоже на артикул — точный поиск по `sku_norm`, потом по началу.
2. Полнотекст.
3. Пусто — `pg_trgm` по небольшому словарю слов, а не по всем товарам. Нашли «амортизатор» — повторили шаг 2 и показали
   «возможно, вы искали».

Словарь собирает `ts_stat('SELECT search FROM products')`: слов в нём на порядки меньше, чем товаров. Он хранит лексемы, то
есть без окончаний; для подсказки нужен словарь исходных слов.

## Проверка примеров

PostgreSQL 17, 200 тысяч коротких названий, время — один прогон с данными в памяти. `sku_norm` и `ts_stat` проверены на
100 тысячах строк; поиск опечаток по словарю целиком не запускался.

## См. также

- [Типы индексов](../index-types/index.md) — устройство GIN и GiST.
- [Каталог и поиск](../../../../system-design/case-studies/catalog-search/index.md) — выбор движка.

## Источники

- [PostgreSQL: Full Text Search, Dictionaries](https://www.postgresql.org/docs/current/textsearch-dictionaries.html)
- [PostgreSQL: pg_trgm](https://www.postgresql.org/docs/current/pgtrgm.html)
