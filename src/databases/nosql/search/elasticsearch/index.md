# Elasticsearch

Распределённый поисково-аналитический движок поверх Apache Lucene с JSON API по HTTP. Сильные стороны —
полнотекстовый поиск с настраиваемой релевантностью (BM25), фасеты и агрегации, near real-time индексация,
горизонтальное масштабирование шардами и репликами. В архитектуре это не основное хранилище, а производная
проекция данных из primary БД: каталог маркетплейса лежит в PostgreSQL, один сервис пишет его в индекс, поиск
и фасеты читают из Elasticsearch. Второе типовое применение — логи и метрики (Elastic Stack: Elasticsearch,
Logstash/Beats, Kibana).

Актуальная ветка на декабрь 2026 — Elasticsearch 9.6. Подстраницы сверены с её документацией; запросы на живом
кластере не выполнялись. Отличия между версиями отмечены в тексте.

## Подстраницы

- [Маппинг и анализ текста](mapping-and-analysis/index.md) — `text` против `keyword`, multi-fields, `nested`
  против `object`, динамический маппинг и взрыв числа полей, русская морфология, автодополнение на edge n-gram,
  обновляемые синонимы, `_analyze`.
- [Запросы и релевантность](queries-and-relevance/index.md) — query и filter context, `bool`, кэши, BM25,
  `function_score` и `rank_feature`, `explain`, profile API, причины медленных запросов.
- [Фасеты и пагинация](facets-and-pagination/index.md) — `terms` и `nested`-агрегации по характеристикам,
  `post_filter` для мультивыбора, предел `max_result_window`, `search_after` и PIT, почему не scroll.
- [Индексация и синхронизация с PostgreSQL](indexing-and-sync/index.md) — refresh и translog, Bulk API с разбором
  частичных ошибок и 429, внешние версии, outbox и CDC, переиндексация без простоя через алиасы, `_reindex`.
- [Кластер и эксплуатация](cluster-and-operations/index.md) — число и размер шардов, heap и файловый кэш, circuit
  breakers, что гарантирует подтверждённая запись, медленные логи, диагностика, типовые аварии.
- [Векторный поиск](vector-search/index.md) — `dense_vector`, HNSW и квантизация, kNN с фильтрами, гибридный поиск
  через RRF.

## С чего начать при проблеме

| Симптом | Куда смотреть |
|---|---|
| документ записан, но поиском не находится | [indexing-and-sync](indexing-and-sync/index.md): refresh; затем [mapping-and-analysis](mapping-and-analysis/index.md): `_analyze` |
| запрос находит не то или не в том порядке | [queries-and-relevance](queries-and-relevance/index.md): `explain` |
| `term`-запрос по строке ничего не возвращает | [mapping-and-analysis](mapping-and-analysis/index.md): `text` против `keyword` |
| запрос стал медленным | [queries-and-relevance](queries-and-relevance/index.md): profile; [cluster-and-operations](cluster-and-operations/index.md): медленные логи |
| `Result window is too large` | [facets-and-pagination](facets-and-pagination/index.md) |
| фасет показывает только выбранное значение | [facets-and-pagination](facets-and-pagination/index.md): `post_filter` |
| `Limit of total fields [1000] has been exceeded` | [mapping-and-analysis](mapping-and-analysis/index.md): динамический маппинг |
| в индексе старая цена или воскрес удалённый товар | [indexing-and-sync](indexing-and-sync/index.md): версии и удаления |
| bulk отвечает 200, но части документов нет | [indexing-and-sync](indexing-and-sync/index.md): разбор `items` |
| 429 на запись или поиск | [indexing-and-sync](indexing-and-sync/index.md): backoff; [cluster-and-operations](cluster-and-operations/index.md): пулы и breakers |
| кластер жёлтый или красный, шард не назначается | [cluster-and-operations](cluster-and-operations/index.md): `allocation/explain` |
| запись падает с `cluster_block_exception` | [cluster-and-operations](cluster-and-operations/index.md): диск |
| нужно поменять тип поля или анализатор | [indexing-and-sync](indexing-and-sync/index.md): алиасы и переиндексация |

## Особенности, которые определяют эксплуатацию

- Поиск near real-time: записанный документ появляется в выдаче после refresh, по умолчанию раз в секунду. GET по
  идентификатору возвращает актуальную версию сразу.
- Маппинг существующего поля и число primary-шардов не меняются. Любое такое изменение — новый индекс и
  переналивка, поэтому приложение с первого дня работает через алиас, а полная переиндексация из БД должна быть
  штатной операцией.
- Транзакций и изоляции между документами нет, атомарна только операция над одним документом. Согласованность с
  primary БД — eventual, и обеспечивает её приложение: [outbox](../../../../distributed-systems/distributed-transactions/outbox/index.md)
  или [CDC](../../../change-data-capture/index.md), идемпотентная запись с внешними версиями, периодическая
  сверка.
- Память делится пополам: heap (не больше 50 % памяти узла и ниже порога compressed oops) и файловый кэш ОС,
  через который читаются сегменты. Нехватка любой из половин выглядит как деградация поиска.
- Шард — единица и масштабирования, и накладных расходов: ориентир 10–50 ГБ на шард, по умолчанию один шард на
  индекс (с 7.0; раньше пять). Избыток мелких шардов вредит сильнее, чем недостаток.
- Перегрузка проявляется отказами с 429 (очереди пулов, лимит памяти индексации, circuit breakers), а не
  замедлением: клиент обязан уметь повторять с backoff.
- Частичный результат — не ошибка: поиск при недоступном шарде и bulk с отклонёнными документами отвечают
  HTTP 200. Проверять нужно `_shards.failed`, `timed_out` и `errors` в теле ответа.
- Кворум master-узлов с 7.0 кластер ведёт сам (до 7.0 — ручная настройка `minimum_master_nodes` и риск
  split-brain); вручную задаётся только `cluster.initial_master_nodes` при первом запуске. Master-eligible узлов
  нужно три.
- Обновление мажорной версии требует, чтобы индексы были созданы не раньше предыдущей мажорной: на 9.x переходят
  с 8.19, индексы из 7.x предварительно переиндексируют.

## Лицензия и OpenSearch

- До 7.10 включительно — Apache 2.0. С 7.11 (2021) исходный код распространяется под SSPL и Elastic License 2.0,
  с осени 2024 года (перед выпуском 8.16) к ним добавлена AGPLv3 — лицензию из трёх выбирает пользователь.
  Готовые сборки распространяются под Elastic License 2.0.
- Базовый набор возможностей бесплатен; часть функций (например, некоторые типы векторных индексов и способы
  объединения выдач) требует платной подписки — перед тем как закладываться на функцию, сверяются с таблицей
  подписок.
- OpenSearch — форк от 7.10.2 под Apache 2.0. API запросов и маппинга в основе совместимы, но с 2021 года продукты
  развиваются независимо: клиенты, плагины, векторный поиск, synonyms API и retriever'ы различаются. Страницы
  этого раздела описывают Elasticsearch и на OpenSearch без проверки не переносятся.

## См. также

- [Search Engines](../index.md) — место поисковых движков в архитектуре, [Solr](../solr/index.md) и
  [Sphinx](../sphinx/index.md).
- [CQRS](../../../../fundamentals/app-architecture/cqrs/index.md) — поисковый индекс как отдельная модель чтения.
- [Vector databases](../../../../ai-engineering/vector-databases/index.md) — когда векторный поиск стоит выносить
  в отдельное хранилище.
- [Pagination](../../../../web-development/api-design/pagination/index.md) — offset и cursor в API поверх поиска.

## Источники

- [Elasticsearch release notes](https://www.elastic.co/docs/release-notes/elasticsearch)
- [Elasticsearch breaking changes](https://www.elastic.co/docs/release-notes/elasticsearch/breaking-changes)
- [Elasticsearch reference](https://www.elastic.co/docs/reference/elasticsearch)
- [Elastic licensing FAQ](https://www.elastic.co/pricing/faq/licensing)
- [Elastic subscriptions](https://www.elastic.co/subscriptions)
