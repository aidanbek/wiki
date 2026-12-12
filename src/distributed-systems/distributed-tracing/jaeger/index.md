# Jaeger

Open-source бэкенд для distributed tracing, изначально созданный в Uber и принятый в CNCF. Собирает span'ы, хранит их и
даёт UI для разбора latency и зависимостей между сервисами (см. [distributed-tracing](../index.md)).

## Архитектура

- **Collector** — принимает span'ы от приложений по OTLP. С v2 (ноябрь 2024) Jaeger — один бинарник на базе
  OpenTelemetry Collector; отдельный agent из v1 deprecated, сам Jaeger v1 — EOL с 31.12.2025.
- **Storage** — бэкенд хранения: Cassandra, Elasticsearch, OpenSearch; локально — Badger или память; ClickHouse —
  экспериментальный (на v2.23); свои бэкенды подключаются через Remote Storage API (gRPC).
- **Query + UI** — поиск трейсов по сервису, операции, тегам и времени.
- Поддерживает adaptive sampling, чтобы балансировать полноту данных и нагрузку.

## Что даёт на практике

- Waterfall-диаграмма trace — сразу видно самый «дорогой» span.
- Граф сервисных зависимостей по реальному трафику.
- Поиск по тегам (например, по конкретному user id или ошибке).

## Когда выбирать

- Нужен зрелый, масштабируемый бэкенд под большой объём трейсов в Kubernetes-окружении.
- Инструментирование лучше делать через [opentelemetry](../opentelemetry/index.md), а Jaeger использовать как backend; альтернатива со схожей
  нишей — [zipkin](../zipkin/index.md).
