# Zipkin

Один из первых открытых инструментов для трейсов, вышел из Twitter. Сегодня его встречают в старых системах, особенно на
Spring. Для нового проекта берут [Jaeger](../jaeger/index.md) или Tempo.

## Запустить

```bash
docker run --rm -p 9411:9411 openzipkin/zipkin
```

Порт один, 9411: интерфейс, API и приём. Хранение — память, Cassandra, Elasticsearch или MySQL.

## Отправить span

```bash
curl -X POST http://localhost:9411/api/v2/spans -H 'Content-Type: application/json' -d '[{
  "traceId": "4bf92f3577b34da6a3ce929d0e0e4736",
  "id": "00f067aa0ba902b7",
  "name": "get /parts",
  "timestamp": 1798560000000000,
  "duration": 42000,
  "localEndpoint": {"serviceName": "catalog"}
}]'
```

Ответ 202. Время и длительность — в **микросекундах**; с миллисекундами трейс окажется в 1970 году.

## Почему не для нового

- OTLP из коробки не принимает: `POST /v1/traces` ответил 404. Нужен модуль zipkin-otel или Collector между ними.
- Экспортёры Zipkin в OpenTelemetry объявлены устаревшими с декабря 2025.
- Старые клиенты передают контекст заголовками B3 (`X-B3-TraceId`), а не `traceparent`. Если рядом живут оба формата,
  включают оба: `OTEL_PROPAGATORS=tracecontext,b3multi`. Иначе трейс рвётся на границе.

## Как уйти

1. Поставить OpenTelemetry Collector: он принимает формат Zipkin на том же порту 9411.
2. Направить его в новое хранилище. Приложения не меняются.
3. Переводить сервисы на OTLP по одному.

## Проверка примеров

Zipkin 3.6.1: приём span'а, отказ на OTLP. Переход через Collector не запускался.

## Источники

- [Zipkin: Quickstart](https://zipkin.io/pages/quickstart.html), [B3 propagation](https://github.com/openzipkin/b3-propagation)
