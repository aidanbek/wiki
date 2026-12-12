# Elasticsearch

Распределённый поисково-аналитический движок поверх Apache Lucene. Schema-flexible, с RESTful JSON API и near-realtime
индексацией.

## Возможности

- Распределённость: шарды + реплики, горизонтальное масштабирование, отказоустойчивость.
- Полнотекстовый поиск (BM25), агрегации, фасеты, geo, автодополнение.
- Mapping/анализаторы текста; ELK/Elastic Stack (Elasticsearch + Logstash/Beats + Kibana) для логов.

## Use cases

- Observability (логи, метрики), поиск в e-commerce, аналитика, full-text по большим объёмам.

## Подводные камни

- Eventual consistency, не для строгих транзакций — дополнение к primary БД.
- Управление маппингом и переиндексацией; ресурсоёмкость по памяти/heap; split-brain без правильного кворума мастеров
  — до 7.0 (`minimum_master_nodes`); с 7.0 кворум кластер ведёт сам, вручную — только `cluster.initial_master_nodes`
  при первом запуске.
- Лицензия: с 7.11 не Apache 2.0, а SSPL/Elastic License (с 2024 года добавлена AGPLv3); форк под Apache 2.0 от
  7.10.2 — OpenSearch.
