# Search Engines

Движки полнотекстового поиска на основе inverted index (терм → список документов). Дают релевантный поиск, фасеты и
автодополнение там, где `LIKE '%...%'` в БД не справляется.

## Как работает

- Inverted index + анализ текста: tokenization, нормализация, stemming/lemmatization, stop-words.
- Релевантность через scoring (TF-IDF, BM25); near-realtime индексация.
- Faceting, фильтры, highlighting, autocomplete, нечёткий поиск.

## Роль в архитектуре

- Не основное хранилище, а дополнение к primary БД: данные индексируются из неё (часто через CDC/ETL).
- Денормализованный индекс «под поиск», eventual consistency с источником.

## Подводные камни

- Синхронизация индекса с БД, переиндексация при смене маппинга, ресурсоёмкость (примеры: Elasticsearch, Solr, Sphinx).

## См. также

- [Elasticsearch](elasticsearch/index.md) — маппинг, релевантность, фасеты, синхронизация с БД и эксплуатация
  на примере каталога.
- [TF-IDF и BM25](elasticsearch/queries-and-relevance/index.md#tf-idf-и-bm25) — чем различаются формулы и что
  настраивают `k1` и `b`.
- [Когда хватит полнотекстового поиска PostgreSQL](elasticsearch/queries-and-relevance/index.md#Когда-хватит-полнотекстового-поиска-postgresql)
  — сравнение с `tsvector`/GIN и критерии, когда отдельный движок не нужен.
