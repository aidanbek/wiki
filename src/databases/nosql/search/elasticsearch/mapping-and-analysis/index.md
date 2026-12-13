# Маппинг и анализ текста в Elasticsearch

Маппинг определяет, во что поле превращается в Lucene: в инвертированный индекс, в колоночные `doc_values`, в оба
сразу или ни во что. Тип существующего поля и его анализатор изменить нельзя — только создать новый индекс и
переналить данные (см. [индексацию и синхронизацию](../indexing-and-sync/index.md)). Поэтому маппинг каталога
проектируют заранее и явно, а не получают из первого проиндексированного документа. Сверено с документацией
Elasticsearch 9.6.

## text и keyword

| | `text` | `keyword` |
|---|---|---|
| Что индексируется | токены после анализатора | значение целиком, одним термом |
| Запросы | `match`, `match_phrase`, `multi_match` | `term`, `terms`, `prefix`, `range` |
| Сортировка, агрегации | нет: `fielddata` по умолчанию `false` | да: `doc_values` по умолчанию `true` |
| Нормы длины поля (`norms`) | включены | выключены |
| Типичные поля каталога | название, описание | бренд, артикул, статус, идентификаторы |

- `term` по полю `text` ищет терм как есть, без анализа запроса. `term: {"name": "Фильтр"}` ничего не найдёт: в
  индексе лежит `фильтр`. Для `text` — `match`, для `keyword` — `term`.
- `keyword` чувствителен к регистру и пробелам. Нормализацию задаёт `normalizer` — анализатор без токенизатора,
  который применяется и при индексации, и к значению в `term`-запросе.
- Числовые идентификаторы (`brand_id`, `category_id`), по которым не делают `range`, документация советует маппить
  как `keyword`: `term` по `keyword` обычно быстрее, чем по числовому типу.
- `ignore_above` у явно объявленного `keyword` по умолчанию 2147483647, то есть не ограничивает. Значение длиннее
  32766 байт в UTF-8 приводит к отказу всего документа, поэтому для полей с пользовательским вводом ставят
  `ignore_above: 8191` или меньше — длинные значения просто не попадут в индекс поля.
- `fielddata: true` на `text` строит структуру для агрегаций в heap при первом обращении. Это прямой путь к
  срабатыванию circuit breaker; правильный ответ на «нужна агрегация по текстовому полю» — подполе `keyword`.

**Multi-fields.** Одно значение из `_source` индексируется несколькими способами через `fields`. Для каталога это
основной приём: название — `text` с русским анализатором, плюс подполе для автодополнения, плюс `keyword` для
сортировки. Каждое подполе считается в лимит полей и занимает место на диске, так что «на всякий случай» их не
добавляют.

## Маппинг товара

Индекс создаётся с версией в имени, приложение работает через алиас `products`:

```console
PUT /products_v3
{
  "settings": {
    "number_of_shards": 1,
    "number_of_replicas": 1,
    "analysis": {
      "char_filter": {
        "yo": {"type": "mapping", "mappings": ["ё => е", "Ё => Е"]},
        "article_chars": {"type": "pattern_replace", "pattern": "[^\\p{L}\\p{N}]", "replacement": ""}
      },
      "filter": {
        "russian_stop": {"type": "stop", "stopwords": "_russian_"},
        "russian_stemmer": {"type": "stemmer", "language": "russian"},
        "parts_synonyms": {"type": "synonym_graph", "synonyms_set": "auto-parts", "updateable": true},
        "prefix_2_15": {"type": "edge_ngram", "min_gram": 2, "max_gram": 15}
      },
      "normalizer": {
        "article": {"type": "custom", "char_filter": ["article_chars"], "filter": ["lowercase"]}
      },
      "analyzer": {
        "ru_index": {
          "type": "custom",
          "char_filter": ["yo"],
          "tokenizer": "standard",
          "filter": ["lowercase", "russian_stop", "russian_stemmer"]
        },
        "ru_search": {
          "type": "custom",
          "char_filter": ["yo"],
          "tokenizer": "standard",
          "filter": ["lowercase", "russian_stop", "russian_stemmer", "parts_synonyms"]
        },
        "prefix_index": {
          "type": "custom",
          "char_filter": ["yo"],
          "tokenizer": "standard",
          "filter": ["lowercase", "prefix_2_15"]
        },
        "prefix_search": {
          "type": "custom",
          "char_filter": ["yo"],
          "tokenizer": "standard",
          "filter": ["lowercase"]
        }
      }
    }
  },
  "mappings": {
    "dynamic": "strict",
    "properties": {
      "id": {"type": "keyword"},
      "name": {
        "type": "text",
        "analyzer": "ru_index",
        "search_analyzer": "ru_search",
        "fields": {
          "prefix": {"type": "text", "analyzer": "prefix_index", "search_analyzer": "prefix_search"},
          "sort": {"type": "keyword", "normalizer": "lowercase", "ignore_above": 256}
        }
      },
      "brand": {
        "type": "keyword",
        "fields": {
          "text": {"type": "text", "analyzer": "ru_index", "search_analyzer": "ru_search"}
        }
      },
      "article": {"type": "keyword", "normalizer": "article"},
      "oem_numbers": {"type": "keyword", "normalizer": "article"},
      "category_path": {"type": "keyword"},
      "min_price": {"type": "scaled_float", "scaling_factor": 100},
      "in_stock": {"type": "boolean"},
      "popularity": {"type": "rank_feature"},
      "updated_at": {"type": "date"},
      "attributes": {
        "type": "nested",
        "properties": {
          "name": {"type": "keyword"},
          "value": {"type": "keyword"}
        }
      },
      "applicability": {
        "type": "nested",
        "properties": {
          "make": {"type": "keyword"},
          "model": {"type": "keyword"},
          "year_from": {"type": "short"},
          "year_to": {"type": "short"}
        }
      },
      "offers": {
        "type": "nested",
        "properties": {
          "seller_id": {"type": "keyword"},
          "price": {"type": "scaled_float", "scaling_factor": 100},
          "quantity": {"type": "integer"},
          "delivery_days": {"type": "short"}
        }
      }
    }
  }
}
```

Что здесь решено:

- `article` и `oem_numbers` — `keyword` с нормализатором: `OC 90`, `oc-90` и `OC90` сводятся к `oc90`. Артикул
  ищут точным совпадением, морфология ему только вредит. Массив OEM-номеров отдельного типа не требует: любое поле
  может содержать несколько значений.
- `brand` — `keyword` для фильтра и фасета, подполе `brand.text` — для полнотекстового поиска тем же анализатором,
  что и название (зачем — см. `cross_fields` в [запросах](../queries-and-relevance/index.md)).
- `min_price` и `in_stock` — денормализованные значения из офферов на уровне товара: фильтр и сортировка по ним не
  требуют `nested`-запроса. Пересчитывает их сервис-писатель.
- `popularity` — `rank_feature`: только для подмешивания в релевантность (см.
  [запросы и релевантность](../queries-and-relevance/index.md)), сортировать и агрегировать по нему нельзя.
- `dynamic: strict` — документ с неизвестным полем отклоняется.

## object и nested

Массив объектов в типе `object` расплющивается в независимые многозначные поля: связь между значениями одного
объекта теряется. Для применимости `[{make: "toyota", model: "camry"}, {make: "kia", model: "rio"}]` в индексе
окажутся `applicability.make: [toyota, kia]` и `applicability.model: [camry, rio]`, и запрос «Toyota Rio» найдёт
этот товар.

`nested` индексирует каждый объект массива отдельным скрытым документом Lucene в том же сегменте рядом с
родителем. Цена:

- товар с 300 строками применимости и 20 офферами — это 321 документ Lucene; ориентир «до 200 млн документов на
  шард» считается по ним;
- любое изменение, включая цену одного оффера, переиндексирует товар вместе со всеми вложенными документами;
- запросы и агрегации идут через `nested`-обёртки и стоят дороже плоских;
- лимиты: `index.mapping.nested_fields.limit` — 100 разных `nested`-полей в индексе,
  `index.mapping.nested_objects.limit` — 10 000 вложенных объектов на документ.

| Задача | Выбор |
|---|---|
| одиночный вложенный объект (габариты, производитель) | `object` |
| массив объектов, условия по нескольким полям одного объекта | `nested` |
| произвольные пары ключ-значение, нужен только точный фильтр | `flattened` |
| массив часто и независимо меняется (остатки, цены тысяч продавцов) | отдельный индекс или денормализация на уровень товара |

`flattened` маппит весь объект одним полем: все значения — `keyword`, лимит полей не расходуется, но нет ни
числовых диапазонов, ни анализа текста.

## Динамический маппинг и взрыв числа полей

По умолчанию (`dynamic: true`) неизвестное поле добавляется в маппинг по первому значению: строка становится `text`
с подполем `.keyword` (`ignore_above: 256`), целое — `long`, дробное — `float`. Проблем три:

- тип угадан по первому документу: `"year": "2019"` даст `text`, и следующий документ с числом ляжет как строка,
  а диапазонный фильтр работать не будет;
- каждая строка индексируется дважды, как `text` и как `keyword`;
- число полей растёт без контроля.

Последнее — «mapping explosion». Если характеристики товара класть объектом
`{"Диаметр, мм": 76, "Тип резьбы": "M20x1.5"}`, каждая новая характеристика создаёт поле. Маппинг хранится в
состоянии кластера, которое рассылается всем узлам; на каждое поле каждый узел тратит heap. Защита —
`index.mapping.total_fields.limit`, по умолчанию 1000. В лимит входят поля, объекты, алиасы полей и подполя
multi-fields; каждый уровень пути считается отдельно. При превышении запрос падает с
`Limit of total fields [1000] has been exceeded`. Поднимать лимит — лечить симптом.

| `dynamic` | Неизвестное поле |
|---|---|
| `true` | добавляется в маппинг и индексируется |
| `runtime` | добавляется как runtime-поле: не индексируется, вычисляется из `_source` при запросе |
| `false` | остаётся в `_source`, но не индексируется и не ищется |
| `strict` | документ отклоняется |

Для каталога: `strict` на корне, характеристики — массив `nested`-объектов `{name, value}` с фиксированным числом
полей либо `flattened`. Настройка `index.mapping.total_fields.ignore_dynamic_beyond_limit: true` заставляет
игнорировать поля сверх лимита (их имена попадают в `_ignored`) вместо отказа — это для логов, не для каталога.

Типы документов (`_type`) в API давно удалены; `_doc` в путях `PUT /index/_doc/1` — фиксированное имя
эндпоинта, а не тип.

## Анализаторы

Анализатор — цепочка «char filters → tokenizer → token filters». Он применяется при индексации (`analyzer`) и
к тексту запроса (`search_analyzer`, по умолчанию тот же). Результат проверяют через `_analyze` до того, как
заливать данные:

```console
GET /products_v3/_analyze
{
  "analyzer": "ru_index",
  "text": "Колодки тормозные передние для Тойоты"
}
```

В ответе — список токенов с позициями: усечённые основы слов (вида `колодк`, `тормозн`) без предлога «для»,
который убирает стоп-фильтр. Вариант с `"field": "name"` берёт анализатор из маппинга поля, с `"explain": true`
показывает вывод каждого шага цепочки.

**Русская морфология.** Встроенный анализатор `russian` — это `standard`-токенизатор, `lowercase`, стоп-слова
`_russian_` и стеммер Snowball. Стеммер отрезает окончания по правилам, без словаря:

- формы одного слова обычно сводятся к одной основе, но не всегда (`ребёнок` и `дети` — разные основы);
- разные слова могут склеиться в одну основу — это даёт лишние совпадения;
- буквы «ё» и «е» стеммер не объединяет, поэтому в начале цепочки стоит `mapping`-фильтр;
- слова, которые стеммить нельзя (бренды, модели), защищают параметром `stem_exclusion` встроенного анализатора
  или фильтром `keyword_marker` в собственном.

Словарная лемматизация доступна через фильтр `hunspell` (словари кладутся на каждый узел) или сторонние плагины
морфологии. Плагин привязан к версии Elasticsearch и усложняет обновление, а в управляемых облаках может быть
недоступен; начинать стоит со стеммера и замерять качество на реальных запросах.

**Автодополнение.** Варианты:

| Способ | Как работает | Когда |
|---|---|---|
| `edge_ngram` при индексации | в индекс пишутся префиксы каждого слова | подсказки по словам в любом порядке, префикс артикула |
| `search_as_you_type` | готовый тип: подполя `._2gram`, `._3gram`, `._index_prefix`, запрос `multi_match` типа `bool_prefix` | то же, без ручной настройки анализаторов |
| completion suggester | отдельная структура в памяти, префикс всей строки | подсказки с известным порядком слов (названия категорий, популярные запросы) |

Для `edge_ngram` важны три вещи. Значения по умолчанию `min_gram: 1`, `max_gram: 2` документация сама называет
почти бесполезными — их задают явно. N-граммы строят только при индексации: если тот же анализатор применить
к запросу, «кол» превратится в `ко`, `кол` и найдёт всё на «ко», поэтому у подполя отдельный `search_analyzer` без
n-грамм. Запрос длиннее `max_gram` не совпадёт ни с одним префиксом — либо `max_gram` с запасом, либо фильтр
`truncate` в поисковом анализаторе.

```console
GET /products/_search
{
  "size": 5,
  "_source": ["name", "brand"],
  "query": {
    "match": {"name.prefix": {"query": "торм кол", "operator": "and"}}
  }
}
```

## Синонимы

Синонимы применяют при поиске, а не при индексации: правила меняются без переиндексации, а статистика термов не
искажается. Для поисковых анализаторов предназначен фильтр `synonym_graph` — он корректно обрабатывает
многословные синонимы.

Три способа хранить правила:

| Хранение | Обновление |
|---|---|
| в настройках фильтра (`synonyms`) | только пересозданием индекса; большие наборы раздувают состояние кластера |
| файл (`synonyms_path`) | файл на каждом узле, затем `POST /products/_reload_search_analyzers` |
| набор через synonyms API (`synonyms_set`) | запрос к API, анализаторы перезагружаются сами |

Synonyms API общедоступен с 8.10. Набор — до 100 000 правил по умолчанию (`synonyms.max_synonym_rules`), наборы,
созданные через API, работают только при поиске.

```console
PUT /_synonyms/auto-parts
{
  "synonyms_set": [
    {"id": "battery", "synonyms": "акб, аккумулятор, аккумуляторная батарея"},
    {"id": "coolant", "synonyms": "тосол, антифриз, охлаждающая жидкость"},
    {"id": "cv-joint", "synonyms": "граната => шрус"}
  ]
}
```

Запись через запятую — равнозначные термы, `=>` — односторонняя замена. `PUT` заменяет набор целиком и по
умолчанию перезагружает поисковые анализаторы всех индексов, которые его используют. Тонкости:

- `updateable: true` на фильтре разрешает перезагрузку правил и одновременно запрещает использовать анализатор
  с этим фильтром при индексации;
- правила проходят через фильтры, стоящие перед `synonym_graph`: в цепочке `ru_search` они будут приведены к
  нижнему регистру и простеммлены, как и текст запроса. Фильтры, порождающие несколько токенов на позицию
  (`ngram`, `word_delimiter_graph`, `multiplexer`), перед синонимами дают ошибку;
- `lenient` по умолчанию равен `updateable`: с `true` правило, которое не удалось разобрать (например, целиком из
  стоп-слов), молча пропускается. Проверка — `_analyze` с анализатором `ru_search`;
- набор должен существовать до создания индекса, который на него ссылается.

## doc_values, _source и что можно отключить

- `doc_values` — колоночное хранение на диске для сортировки, агрегаций и скриптов; читается через файловый кэш
  ОС, а не из heap. Для полей, по которым только фильтруют, `doc_values: false` экономит диск.
- `index: false` — поле не ищется, но остаётся в `_source` и, если `doc_values` включены, доступно для агрегаций.
- `norms: false` на `text` убирает нормализацию по длине поля: уместно для полей, где длина не должна влиять
  на оценку.
- `enabled: false` на объекте — содержимое не разбирается вообще, только хранится в `_source`.
- `_source` отключать не стоит: без него не работают `_reindex`, `update` и подсветка.

## Чек-лист

- Маппинг объявлен явно, на корне `dynamic: strict`; характеристики не создают полей.
- У каждого строкового поля осознанный выбор: `text`, `keyword` или оба через multi-fields.
- Артикулы и номера — `keyword` с нормализатором, без морфологии.
- Анализаторы проверены через `_analyze` на реальных запросах пользователей.
- Синонимы — search-time, набор в synonyms API, анализатор индексации их не содержит.
- Имя индекса с версией, приложение ходит через алиас.

## Источники

- [Text field type](https://www.elastic.co/docs/reference/elasticsearch/mapping-reference/text)
- [Keyword type family](https://www.elastic.co/docs/reference/elasticsearch/mapping-reference/keyword)
- [Nested field type](https://www.elastic.co/docs/reference/elasticsearch/mapping-reference/nested)
- [Mapping limit settings](https://www.elastic.co/docs/reference/elasticsearch/index-settings/mapping-limit)
- [Dynamic mapping](https://www.elastic.co/docs/manage-data/data-store/mapping/dynamic-mapping)
- [Language analyzers](https://www.elastic.co/docs/reference/text-analysis/analysis-lang-analyzer)
- [Edge n-gram tokenizer](https://www.elastic.co/docs/reference/text-analysis/analysis-edgengram-tokenizer)
- [Search-as-you-type field type](https://www.elastic.co/docs/reference/elasticsearch/mapping-reference/search-as-you-type)
- [Synonym graph token filter](https://www.elastic.co/docs/reference/text-analysis/analysis-synonym-graph-tokenfilter)
- [Search with synonyms](https://www.elastic.co/docs/solutions/search/full-text/search-with-synonyms)
