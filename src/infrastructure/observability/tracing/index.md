# Distributed Tracing

Трейс показывает путь одного запроса через сервисы: где он был, сколько ждал и где упал. Логи и метрики отвечают на это
только для одного сервиса.

## Модель

- **Trace** — весь путь, у него один trace id.
- **Span** — одна операция: HTTP-вызов, запрос в базу. Есть начало, длительность, атрибуты и родитель.
- **Link** — связь с операцией из другого трейса.

## Как контекст переходит между сервисами

Заголовок `traceparent` из стандарта W3C:

```text
00-9db636e7b5de96d8d8e45f9c9ac01954-075f5743148fec41-01
│  │                                │                └─ флаги: 01 — трейс записывается
│  │                                └─ span id вызывающего, 16 hex
│  └─ trace id, 32 hex
└─ версия
```

Один сервис не передал заголовок — трейс распался на два. Так бывает с самописным HTTP-клиентом и прокси, который режет
незнакомые заголовки.

## Через очередь

HTTP-библиотеки передают контекст сами, с очередью сложнее: сообщение прочитают позже и в другом процессе. Контекст
кладут в заголовки сообщения. В Go достаточно научить OpenTelemetry читать таблицу заголовков AMQP:

```go
type carrier amqp.Table

func (c carrier) Get(k string) string { s, _ := c[k].(string); return s }
func (c carrier) Set(k, v string)     { c[k] = v }
func (c carrier) Keys() []string      { return slices.Collect(maps.Keys(c)) }
```

```go
headers := amqp.Table{}
otel.GetTextMapPropagator().Inject(ctx, carrier(headers))
```

Получатель делает обратное: `Extract(ctx, carrier(msg.Headers))`.

**Родитель или link.** Если обработка — продолжение родителя, трейс с письмом, ушедшим через час, покажет час. А пачка из
ста сообщений сразу имеет сто причин, родитель же один.

| Случай | Связь |
|---|---|
| Одно сообщение, обработка сразу | можно продолжить трейс |
| Пачка | свой трейс и link на каждое сообщение |
| Отложенная задача, повтор через часы | свой трейс и link |

Опыт: два заказа отправлены из двух запросов, получатель обработал их одной операцией. В Jaeger она лежит в отдельном
трейсе и ссылается на оба:

```text
process orders.created
  FOLLOWS_FROM  9db636e7b5de96d8d8e45f9c9ac01954
  FOLLOWS_FROM  32739dd80a3eb45d308eb5bc51e1051f
```

Имена и атрибуты операций с очередями описаны в semantic conventions: `send orders.created` с видом PRODUCER,
`process orders.created` с видом CONSUMER. Раздел про очереди ещё в разработке, имена могут измениться.

При отправке через [outbox](../../../distributed-systems/distributed-transactions/outbox/index.md) `traceparent` сохраняют
в строке таблицы. Иначе контекст будет от процесса, который разбирает outbox, а не от запроса.

## Сэмплирование

Хранить всё дорого, поэтому записывают часть.

| | Head | Tail |
|---|---|---|
| Когда решают | в начале запроса | когда трейс закончился |
| Что знают | только имя операции | ошибку и длительность |
| Цена | почти ноль | все span'ы держат в памяти до решения |
| Сложность | настройка в приложении | Collector, который видит трейс целиком |

Почему не хватает head: ошибка случается 50 раз в день, пишем 1 % трейсов — получим один такой трейс в два дня.

**Parent-based.** Решение принимает первый сервис, остальные читают флаг из `traceparent`. Без этого каждый бросает
монету сам, и трейсы получаются с дырами.

```text
OTEL_TRACES_SAMPLER=parentbased_traceidratio
OTEL_TRACES_SAMPLER_ARG=0.1
```

**Tail** в Collector: все ошибки, всё медленнее секунды и 5 % остального.

```yaml
processors:
  tail_sampling:
    decision_wait: 30s
    num_traces: 50000
    policies:
      - name: errors
        type: status_code
        status_code: { status_codes: [ERROR] }
      - name: slow
        type: latency
        latency: { threshold_ms: 1000 }
      - name: rest
        type: probabilistic
        probabilistic: { sampling_percentage: 5 }
```

- `num_traces` не меньше, чем новых трейсов в секунду × `decision_wait`. При 2000 в секунду нужно 60 000, и значения по
  умолчанию уже мало: лишние выбросят до решения.
- Память: 60 000 трейсов по 20 span'ов по 1 КБ — около 1,2 ГБ.
- Collector'ов несколько — весь трейс должен попасть в один. Перед ними ставят слой с `loadbalancing` exporter,
  который раскладывает по trace id.
- Приложение при этом отправляет всё. Head 10 % перед tail лишит его тех же 90 % ошибок.

С чего начать: мало трафика — писать всё. Стало дорого — head 5–10 %. Не хватает редких ошибок — tail.

## Инструменты

- [OpenTelemetry](opentelemetry/index.md) — сбор данных, стандарт.
- [Jaeger](jaeger/index.md), [Zipkin](zipkin/index.md) — хранение и просмотр; Grafana Tempo — то же рядом с Loki.

Trace id пишут в [логи](../logging/index.md): из строки с ошибкой сразу открывается трейс.

## Проверка примеров

Передача через RabbitMQ 4.4.2 и link в Jaeger 2.23 — Go 1.27, OpenTelemetry 1.48. Конфигурация `tail_sampling` прошла
проверку `jaeger validate`, под нагрузкой не запускалась. Память — оценка.

## Источники

- [W3C Trace Context](https://www.w3.org/TR/trace-context/)
- [OpenTelemetry: Messaging spans](https://opentelemetry.io/docs/specs/semconv/messaging/messaging-spans/)
- [OpenTelemetry: Tail sampling](https://opentelemetry.io/blog/2022/tail-sampling/),
  [tailsamplingprocessor](https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/processor/tailsamplingprocessor)
