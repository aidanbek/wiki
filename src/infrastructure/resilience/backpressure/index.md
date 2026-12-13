# Backpressure

Backpressure — сигнал от медленного звена быстрому: «притормози». Без него излишек копится в буфере между ними:
очередь RabbitMQ растёт до memory alarm, канал Go растёт до OOM, очередь сокета PHP-FPM — до таймаутов nginx.
Буфер сглаживает всплеск, но не лечит постоянную разницу скоростей; её можно только передать назад producer'у,
отбросить или ускорить consumer'а. Здесь — где в стеке владельца стоят буферы, какой у каждого предел и что
происходит, когда он достигнут.

Сверено с документацией RabbitMQ 4.4 (Flow Control, Queue Length Limit), пакетом `golang.org/x/sync/errgroup` и
документацией nginx (`ngx_http_limit_conn_module`, `ngx_http_upstream_module`) и Traefik v3.8 (`inFlightReq`)
(декабрь 2026). Код на странице не запускался.

## Три ответа на переполнение

| Стратегия | Что происходит | Где уместна |
|---|---|---|
| блокировать producer'а | он ждёт, пока освободится место | producer может подождать: фоновый импорт, воркер, внутренний конвейер |
| отказать | producer получает ошибку и решает сам | синхронный запрос пользователя: лучше быстрый отказ, чем долгое ожидание |
| отбросить | теряются самые старые или самые новые элементы | данные, которые устаревают: метрики, позиция курьера, превью |

Четвёртый вариант — безграничный буфер — выглядит как отсутствие проблемы, пока не кончится память. Каждый буфер
в системе должен иметь предел и явно выбранную стратегию на его достижение.

Блокировка распространяется назад по цепочке: заблокированный producer сам перестаёт читать свой вход, и давление
доходит до источника. Это и есть backpressure в узком смысле. На границе с пользователем блокировку превращают в
отказ: пользователь не будет ждать минуту, это задача [load shedding](../load-shedding/index.md).

## Карта буферов в стеке

| Звено | Буфер | Предел | При достижении |
|---|---|---|---|
| клиент → Traefik | соединения entrypoint | `inFlightReq.amount` | 429 |
| Traefik/nginx → PHP-FPM | `limit_conn`, `max_conns` | заданное число | 503 или 502 |
| nginx → PHP-FPM | очередь accept сокета | `listen.backlog`, обрезается до `net.core.somaxconn` | отказ соединения: 502 на Unix-сокете, 504 по таймауту на TCP |
| PHP-FPM | воркеры | `pm.max_children` | запросы ждут в очереди сокета |
| приложение → RabbitMQ | сокет соединения | flow control, memory и disk alarm | публикация замедляется или зависает |
| очередь RabbitMQ | сообщения в очереди | `max-length`, `max-length-bytes` | `drop-head`, `reject-publish`, `reject-publish-dlx` |
| RabbitMQ → consumer | неподтверждённые сообщения | `prefetch` (`basic.qos`) | брокер не выдаёт новых до ack |
| горутины Go | буферизованный канал, семафор | ёмкость канала, `SetLimit` | отправитель блокируется |

## PHP-FPM

У PHP-FPM фиксированное число воркеров, и это естественный предел одновременности. Буфер перед ним — очередь
accept сокета длиной `listen.backlog`. Расчёт `pm.max_children` по памяти и зависимостям, размер очереди и что
видит nginx при её переполнении — в
[PHP Runtime](../../../languages/php/runtime/index.md#listenbacklog-очередь-перед-пулом).

Главное для backpressure: очередь сокета не знает о таймаутах. Запрос, простоявший в ней дольше
`fastcgi_read_timeout`, будет выполнен, хотя клиент уже получил 504. Поэтому очередь делают короткой (на
секунды, а не минуты), а отказ лишним переносят выше — в nginx (`limit_conn`, `max_conns`) или Traefik
(`inFlightReq`), см. [Load Shedding](../load-shedding/index.md). Отдельно — 30 воркеров на под и 10 подов означают до
300 соединений с PostgreSQL: предел пула воркеров должен сходиться с пределом базы, см.
[Connection Pooling](../../../databases/performance/connection-pooling/index.md).

## RabbitMQ

У брокера четыре механизма, и они срабатывают на разных уровнях.

**Prefetch** — предел со стороны consumer'а. `basic.qos` ограничивает число выданных, но не подтверждённых
сообщений; без него брокер выталкивает воркеру всю очередь. Это главный регулятор: consumer берёт ровно столько,
сколько успевает обработать, остальное ждёт в очереди. Подбор значения и метрика consumer capacity — в
[надёжной доставке](../../message-queues/rabbitmq/reliability/index.md#prefetch).

**Publisher confirms** — обратная связь для producer'а. Брокер подтверждает каждое сообщение `basic.ack`, а при
отказе очереди принять его — `basic.nack`. Publisher, который ограничивает число неподтверждённых публикаций
(окно confirms), автоматически замедляется, когда брокер не успевает писать на диск или реплицировать.
Подробности — в [надёжной доставке](../../message-queues/rabbitmq/reliability/index.md#Сторона-publisherа).

**Flow control** — штатное торможение. Соединение, которое публикует быстрее, чем очереди успевают принимать,
переходит в состояние `flow`: брокер несколько раз в секунду приостанавливает чтение из его сокета. Настройки не
требует, для клиента выглядит как узкий канал. Постоянный `flow` значит, что узкое место в диске, репликации или
consumer'ах.

**Memory и disk alarm** — аварийная остановка. При превышении `vm_memory_high_watermark` или падении свободного
места ниже `disk_free_limit` на любом узле блокируются все публикующие соединения кластера. Consumer'ы продолжают
работать — так брокер выходит из alarm. Для приложения публикация просто зависает. Пороги и поведение — в
[эксплуатации RabbitMQ](../../message-queues/rabbitmq/operations/index.md#alarms-память-и-диск).

**Лимит длины очереди** — предел на сам буфер.

| `overflow` | Что происходит при достижении `max-length` | Что видит publisher |
|---|---|---|
| `drop-head` (по умолчанию) | удаляются самые старые сообщения, при наличии DLX — уходят туда | ничего: потеря молчаливая |
| `reject-publish` | новые сообщения не принимаются | `basic.nack` при включённых confirms |
| `reject-publish-dlx` | новые сообщения отклоняются и уходят в DLX | `basic.nack` |

- Лимит задают policy (`max-length`, `max-length-bytes`, `overflow`), а не аргументами при объявлении: его можно
  поменять без пересоздания очереди. Если заданы оба, действует меньшее значение.
- Если сообщение маршрутизируется в несколько очередей и одна его отклонила, publisher получит `basic.nack`, но
  остальные очереди сообщение примут. Повторная публикация даст в них дубликат.
- quorum-очереди считают в лимит и сообщения, ожидающие at-least-once dead lettering; classic — только готовые к
  выдаче.

Как это складывается в backpressure для HTTP-запроса, который публикует событие:

```text
consumer медленный → очередь растёт → max-length + reject-publish → nack → publisher решает
                                     → без лимита: память брокера → memory alarm → публикация зависает у всех
```

Второй сценарий хуже: зависает публикация во все очереди, а не в одну медленную. Отсюда правила:

- у каждой очереди есть `max-length` через policy, на критичных — `reject-publish`, чтобы переполнение было видно;
- у публикации из HTTP-запроса есть таймаут; событие, которое не удалось опубликовать, лежит в
  [outbox](../../../distributed-systems/distributed-transactions/outbox/index.md), а не теряется;
- publisher и consumer живут в разных соединениях: блокировка публикации не должна останавливать подтверждения;
- алерт на рост очереди и на соединения в состоянии `blocked` ставят раньше, чем лимит сработает.

## Go: каналы и семафоры

В Go буферизованный канал — готовый ограниченный буфер с блокировкой: отправка в заполненный канал ждёт, пока
получатель не заберёт элемент. Давление передаётся назад без дополнительного кода.

```go
package pipeline

import (
	"context"
	"errors"
)

var ErrFull = errors.New("buffer full")

type Queue[T any] struct {
	items chan T
}

func NewQueue[T any](size int) *Queue[T] {
	return &Queue[T]{items: make(chan T, size)}
}

func (q *Queue[T]) Put(ctx context.Context, item T) error {
	select {
	case q.items <- item:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (q *Queue[T]) TryPut(item T) error {
	select {
	case q.items <- item:
		return nil
	default:
		return ErrFull
	}
}

func (q *Queue[T]) Items() <-chan T {
	return q.items
}
```

`Put` блокирует producer'а до появления места или до отмены контекста, `TryPut` отказывает сразу. Третья
стратегия — отбросить старое — делается так же через `select`: при полном канале вычитать один элемент и положить
новый.

Ограничение числа одновременных задач — `errgroup` с `SetLimit`:

```go
g, ctx := errgroup.WithContext(ctx)
g.SetLimit(8)

for _, id := range ids {
	g.Go(func() error {
		return process(ctx, id)
	})
}

return g.Wait()
```

- `Go` блокируется, пока число активных горутин не опустится ниже предела: цикл сам тормозит на скорости
  обработки.
- `TryGo` не блокируется и возвращает `false`, если места нет, — это вариант с отказом.
- Небуферизованный канал — частный случай с нулевым буфером: каждая отправка ждёт получателя.

Чего не делать: запускать горутину на каждое входящее сообщение без предела. Горутины дешёвые, но память под
обрабатываемые данные, соединения с базой и сокеты к соседям — нет.

## Воркеры очередей Laravel

Воркер `queue:work` берёт по одному заданию, то есть его одновременность — число процессов воркеров. Ускорить
consumer'а — значит добавить процессов, но каждый новый процесс — ещё одно соединение с базой и ещё одна доля
нагрузки на внешний API. Предел нагрузки на зависимость задают явно:

- число процессов воркеров на очередь (Horizon: `maxProcesses` по очередям);
- ограничение частоты внутри задания — `RateLimited` middleware и `Redis::throttle()`; задание, не получившее
  слот, возвращается в очередь с задержкой, а не выполняется;
- отдельная очередь для медленной зависимости, чтобы её задания не занимали воркеры остальных
  (см. [Bulkhead](../bulkhead/index.md)).

Повторы заданий и их бюджет — в
[Retry-Mechanisms](../../async-processing/patterns/retry-mechanisms/index.md).

## Что мониторить

| Метрика | Что показывает |
|---|---|
| глубина очереди и её производная | растёт ли разница скоростей; производная важнее значения |
| возраст самого старого сообщения | сколько ждёт обработка; ближе к SLO, чем глубина |
| consumer capacity RabbitMQ | хватает ли consumer'ов |
| соединения в `flow` и `blocked` | брокер тормозит publisher'ов |
| `listen queue`, `max children reached` PHP-FPM | пул воркеров заполнен |
| доля `basic.nack` и отказов публикации | сработал лимит очереди |

Очередь, которая растёт час, — не всплеск. Её разбирают так: если consumer'ы упираются в CPU или в зависимость,
добавление воркеров не поможет, нужно ограничить producer'а или отказаться от части работы.

## Типичные ошибки

| Ошибка | Что происходит | Что делать |
|---|---|---|
| consumer без `prefetch` | один воркер забирает всю очередь, память растёт | `basic.qos` с подобранным значением |
| очередь без `max-length` | при медленном consumer'е — memory alarm и остановка всех publisher'ов | лимит через policy |
| `drop-head` на очереди с важными событиями | сообщения теряются молча | `reject-publish` и confirms |
| синхронная публикация без таймаута | HTTP-запрос висит вместе с заблокированным соединением | таймаут, outbox |
| длинный `listen.backlog` | запросы выполняются после таймаута клиента | короткая очередь, отказ на прокси |
| горутина на каждое сообщение | OOM и исчерпание соединений | семафор или `errgroup.SetLimit` |
| добавить воркеров при перегруженной зависимости | зависимость падает, очередь растёт быстрее | лимит частоты на зависимость |

## См. также

- [Load Shedding](../load-shedding/index.md) — отказ лишним запросам, лимиты nginx и Traefik.
- [Надёжная доставка в RabbitMQ](../../message-queues/rabbitmq/reliability/index.md) — confirms, prefetch, DLX.
- [Эксплуатация RabbitMQ](../../message-queues/rabbitmq/operations/index.md) — alarms, flow control, policies.
- [PHP Runtime](../../../languages/php/runtime/index.md) — `pm.max_children`, `listen.backlog`.
- [Pod Lifecycle](../../containerization/k8s/pod-lifecycle/index.md) — readiness как снятие пода с трафика.
- [Rate Limiting](../rate-limiting/index.md) — ограничение частоты на входе.
- [Performance](../../../fundamentals/performance/index.md) — измерение задержки и пропускной способности.

## Источники

- [RabbitMQ 4.4: Flow Control](https://www.rabbitmq.com/docs/flow-control)
- [RabbitMQ 4.4: Queue Length Limit](https://www.rabbitmq.com/docs/maxlength)
- [Go: golang.org/x/sync/errgroup](https://pkg.go.dev/golang.org/x/sync/errgroup)
- [nginx: ngx_http_limit_conn_module](https://nginx.org/en/docs/http/ngx_http_limit_conn_module.html)
- [nginx: ngx_http_upstream_module](https://nginx.org/en/docs/http/ngx_http_upstream_module.html)
- [Traefik v3.8: InFlightReq](https://doc.traefik.io/traefik/reference/routing-configuration/http/middlewares/inflightreq/)
