# Bulkhead

Bulkhead делит общий ресурс на отсеки, чтобы медленная или сломанная зависимость исчерпала только свой отсек, а не
весь пул. Название — от переборок в корпусе корабля: пробоина затапливает один отсек, а не всё судно. Ресурсом
бывают воркеры PHP-FPM, процессы очередей, соединения с базой и HTTP-соединения, поды в Kubernetes. Здесь — как
считать размер отсеков и как сделать их на каждом уровне стека.

Сверено с документацией PHP-FPM (php.net), nginx (`ngx_http_upstream_module`), Traefik v3.8, Laravel 13.x (Cache,
Horizon), golang.org/x/sync/semaphore и failsafe-go v0.9.8 (декабрь 2026). Код на странице не запускался.

## Зачем: арифметика общего пула

Пул PHP-FPM — 40 воркеров на под. Страница каталога вызывает сервис рекомендаций с таймаутом 2 с. Рекомендации
начинают отвечать по таймауту; на маршрут приходит 30 RPS.

| Вариант | Воркеров занято рекомендациями | Что с остальными маршрутами |
|---|---|---|
| общий пул | 30 × 2 с = 60, больше пула | пул исчерпан, отказывают корзина, чекаут, health check |
| не больше 8 одновременных вызовов рекомендаций | 8 | 32 воркера обслуживают остальное, лишние вызовы сразу уходят в fallback |
| отдельный пул на каталог, 10 воркеров | 10 | каталог отказывает, корзина и чекаут работают |

Отдельный отсек не делает отказ дешевле, он делает его локальным. Это то же, что и
[таймаут](../timeout-strategies/index.md#Как-выбрать-значение) с расчётом «RPS × таймаут», только ограничение
ставится не на время, а на число одновременно занятых единиц.

## Размер отсека

По закону Литтла число одновременных вызовов равно интенсивности, умноженной на время:

```text
отсек = RPS к зависимости × p99 задержки × запас (1,5–2)
```

Для 30 RPS и p99 150 мс это 4,5 × 2 ≈ 9. Отсек меньше — откажут здоровые вызовы в пиках; больше — при отказе
зависимость заберёт больше воркеров, чем нужно. Если сумма отсеков больше пула, отсеки перекрываются и защищают
только от отказа одной зависимости за раз; это обычно приемлемо.

Что делать, когда отсек полон:

- **отказать сразу** — для синхронного пути: fallback или 503, воркер свободен через микросекунды;
- **ждать слот ограниченное время** — если задержка короткая и ожидание меньше остатка дедлайна;
- **ставить в очередь** — для фоновой работы; для HTTP-запроса очередь перед отсеком — это та же задержка,
  только незаметная.

## Уровни изоляции

| Уровень | Ресурс | Инструмент |
|---|---|---|
| вызов внутри запроса | слоты на зависимость | Redis-семафор, `Cache::funnel`; в Go — семафор |
| процесс | воркеры по классам маршрутов | отдельные пулы PHP-FPM |
| прокси | соединения и запросы в полёте к backend'у | `max_conns` в nginx, `inFlightReq` в Traefik |
| фоновая работа | процессы воркеров | отдельные очереди и supervisor'ы Horizon, отдельные consumer'ы |
| база | соединения | отдельные пулы по ролям, `max_connections` на роль |
| кластер | поды, CPU, память | отдельные Deployment, `resources`, квоты namespace |

## PHP-FPM: отдельные пулы

Один master PHP-FPM может держать несколько пулов, у каждого свой `listen` и свой `pm.max_children`. nginx
направляет маршруты в разные сокеты:

```ini
[web]
listen = /run/php/web.sock
pm = static
pm.max_children = 30
request_terminate_timeout = 30s

[admin]
listen = /run/php/admin.sock
pm = static
pm.max_children = 6
request_terminate_timeout = 120s

[health]
listen = /run/php/health.sock
pm = static
pm.max_children = 2
request_terminate_timeout = 2s
```

```nginx
location /api/admin/ {
    fastcgi_pass unix:/run/php/admin.sock;
    include fastcgi_params;
    fastcgi_param SCRIPT_FILENAME $document_root/index.php;
}

location = /health {
    fastcgi_pass unix:/run/php/health.sock;
    include fastcgi_params;
    fastcgi_param SCRIPT_FILENAME $document_root/index.php;
}

location / {
    fastcgi_pass unix:/run/php/web.sock;
    include fastcgi_params;
    fastcgi_param SCRIPT_FILENAME $document_root/index.php;
}
```

- Отдельный пул для health check не даёт readiness probe падать от того, что пользовательский трафик занял все
  воркеры; но проба тогда не видит исчерпание пула — это решают отдельно (см.
  [pod lifecycle](../../containerization/k8s/pod-lifecycle/index.md)).
- Пулы делят OPcache и память пода; документация PHP прямо говорит, что пулы не дают полного разделения. Память
  считают по сумме `pm.max_children` всех пулов, расчёт — в [PHP Runtime](../../../languages/php/runtime/index.md).
- Делят по классам нагрузки (пользовательский трафик, админка, вебхуки, отчёты), а не по каждой зависимости: пулов
  на зависимость в FPM не сделать, вызов зависимости происходит посреди обработки запроса.

## Лимит на зависимость внутри запроса

Чтобы рекомендации не заняли больше 8 воркеров из всех подов, нужен общий счётчик слотов. В FPM — в Redis.
`Cache::funnel` в Laravel 13 работает с любым драйвером кэша, поддерживающим блокировки:

```php
use Illuminate\Support\Facades\Cache;
use Illuminate\Support\Facades\Http;

$recommendations = Cache::funnel('bulkhead:recommendations')
    ->limit(8)
    ->releaseAfter(5)
    ->block(0)
    ->then(
        fn (): array => Http::baseUrl(config('services.reco.url'))
            ->connectTimeout(0.2)
            ->timeout(0.5)
            ->get('/api/for-product/' . $productId)
            ->json('items', []),
        fn (): array => [],
    );
```

- `limit` — слотов на все поды, если кэш общий (Redis); с драйвером `file` или `array` лимит локальный.
- `releaseAfter` — страховка на случай, если процесс умер со слотом; берут чуть больше таймаута вызова.
- `block(0)` — не ждать: синхронному пути ожидание слота не нужно, второе замыкание отдаёт fallback.
- Захват и освобождение слота — два обращения к Redis на вызов; для вызова в 5 мс это заметно, для 200 мс — нет.

Лимит на под вместо лимита на кластер даёт APCu: тот же счётчик, но без сети. При 10 подах слотов на поде берут
`8 / 10`, округляя вверх.

## Прокси: nginx и Traefik

**nginx**, `max_conns` у сервера в `upstream` (бесплатная версия поддерживает его с 1.11.5):

```nginx
upstream reco_backend {
    zone reco_backend 64k;
    server reco.internal:8080 max_conns=50;
}
```

- Без `zone` лимит действует на каждый worker-процесс nginx отдельно.
- Директива `queue`, которая ставит лишние запросы в очередь, есть только в коммерческой версии. В бесплатной
  запрос сверх лимита сразу получает 502.
- С keepalive-соединениями при нескольких worker-процессах суммарное число соединений может превысить `max_conns`.

**Traefik**, middleware `inFlightReq` ограничивает число запросов в обработке и отвечает 429 сверх лимита:

```yaml
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: reports-inflight
spec:
  inFlightReq:
    amount: 20
```

Без `sourceCriterion` запросы группируются по хосту запроса. Документация не говорит, что счётчик общий между
репликами Traefik, — считают, что он на реплику. Middleware вешают на роутер тяжёлого маршрута (отчёты, выгрузки),
чтобы они не заняли все воркеры backend'а. Для перегрузки в целом — [load shedding](../load-shedding/index.md).

## Очереди и воркеры

Одна очередь на всё — общий пул: тысяча заданий синхронизации с медленным 1С задерживает отправку SMS о заказе.
Изоляция — отдельная очередь на зависимость или класс срочности и свои процессы на каждую.

Horizon, два supervisor'а:

```php
'environments' => [
    'production' => [
        'supervisor-critical' => [
            'connection' => 'redis',
            'queue' => ['notifications', 'payments'],
            'balance' => 'auto',
            'minProcesses' => 2,
            'maxProcesses' => 10,
            'timeout' => 30,
        ],
        'supervisor-accounting' => [
            'connection' => 'redis',
            'queue' => ['accounting'],
            'balance' => false,
            'maxProcesses' => 3,
            'timeout' => 300,
        ],
    ],
],
```

- Внутри одного supervisor'а со стратегией `auto` процессы перетекают в очередь с большим хвостом — это общий
  отсек. Изоляция появляется между supervisor'ами: у каждого свой `maxProcesses`.
- `maxProcesses` для очереди, вызывающей внешний сервис, — это и лимит параллельных вызовов к нему.
- В RabbitMQ то же: отдельная очередь и отдельный consumer (Deployment) на зависимость, `prefetch` ограничивает
  число сообщений в работе (см. [надёжная доставка](../../message-queues/rabbitmq/reliability/index.md)).
- Процессы воркеров: [очереди Laravel](../../../languages/php/laravel/queues/index.md).

## База данных

Соединения с PostgreSQL — общий и дорогой ресурс. Отчёт, который открыл 50 соединений, оставляет web-роли
`max_connections` минус 50.

- Отдельные роли для web, воркеров и отчётов (на них же задают
  [`statement_timeout`](../timeout-strategies/index.md#Таймауты-postgresql)), у каждой роли
  `ALTER ROLE … CONNECTION LIMIT n`.
- В PgBouncer пул заводится на пару «база + пользователь», размер задаётся на каждую.
- Отчёты — на реплику, а не на primary.

Размер пулов и формула — в [connection pooling](../../../databases/performance/connection-pooling/index.md).

## Go: семафор

Горутины дешёвые, поэтому ограничивать приходится явно: без лимита медленная зависимость накапливает тысячи
висящих горутин и соединений.

```go
package reco

import (
	"context"
	"errors"

	"golang.org/x/sync/semaphore"
)

var ErrBulkheadFull = errors.New("reco: bulkhead full")

type Client struct {
	sem  *semaphore.Weighted
	call func(context.Context, int64) ([]Item, error)
}

func New(limit int64, call func(context.Context, int64) ([]Item, error)) *Client {
	return &Client{sem: semaphore.NewWeighted(limit), call: call}
}

func (c *Client) ForProduct(ctx context.Context, productID int64) ([]Item, error) {
	if !c.sem.TryAcquire(1) {
		return nil, ErrBulkheadFull
	}
	defer c.sem.Release(1)
	return c.call(ctx, productID)
}
```

`TryAcquire` отказывает сразу; `Acquire(ctx, 1)` ждёт слот до отмены `ctx`, то есть не дольше дедлайна запроса.
Буферизованный канал `make(chan struct{}, n)` делает то же без внешнего пакета.

В failsafe-go — `bulkhead.New[R](n)`, по умолчанию полный bulkhead сразу возвращает `bulkhead.ErrFull`, с
`WithMaxWaitTime` ждёт слот. В цепочке политик он стоит внутри breaker'а и снаружи таймаута; `ErrFull` breaker не
должен считать ошибкой зависимости.

Отдельные пулы соединений тоже работают как переборки: отдельный `*sql.DB` с `SetMaxOpenConns` на отчёты и
отдельный `http.Transport` с `MaxConnsPerHost` на каждую внешнюю зависимость.

## Kubernetes: отдельные Deployment

Самая крупная переборка — разные поды для разных классов нагрузки. Образ один, Deployment разные:

| Deployment | Маршруты или работа | Что даёт отдельность |
|---|---|---|
| `main-backend-web` | витрина, корзина, чекаут | свой HPA по RPS, PDB, приоритет |
| `main-backend-admin` | админка, модерация | тяжёлые запросы модераторов не трогают покупателей |
| `main-backend-webhooks` | входящие вебхуки провайдеров | наплыв вебхуков не занимает пользовательские воркеры |
| `main-backend-worker-critical` | очереди уведомлений и платежей | не ждут заданий синхронизации |
| `main-backend-worker-accounting` | обмен с 1С | медленный 1С занимает только свои поды |

- Маршрутизацию по Deployment делает ingress: разные роутеры Traefik на разные Service.
- `resources.requests` и `limits` у каждого Deployment свои, иначе сосед по узлу заберёт CPU (см.
  [ресурсы](../../containerization/k8s/resources/index.md)); квоты namespace ограничивают целую команду или
  окружение.
- Цена — больше подов и хуже утилизация: у каждого Deployment свой запас. Начинают с двух-трёх классов, а не с
  Deployment на каждый маршрут.

Масштабирование и PDB — в [scaling and availability](../../containerization/k8s/scaling-and-availability/index.md).

## Типичные ошибки

| Ошибка | Что происходит | Что делать |
|---|---|---|
| лимит в памяти процесса FPM | у каждого воркера свой счётчик, лимита нет | Redis или APCu |
| ожидание слота без предела | воркер ждёт слот вместо таймаута — та же блокировка | отказ сразу или ожидание меньше дедлайна |
| отсек равен пулу | изоляции нет | считать по RPS × p99 с запасом |
| слоты не освобождаются при падении процесса | отсек «зарастает» и отказывает всем | TTL слота (`releaseAfter`) |
| одна очередь на все задания | срочные ждут медленных | очередь и supervisor на класс работы |
| `ErrFull` считается отказом breaker'ом | breaker размыкается из-за своей же нагрузки | исключить отказ bulkhead из ошибок |
| Deployment на каждый маршрут | ресурсы размазаны, запас умножен | два-три класса нагрузки |

## См. также

- [Timeout Strategies](../timeout-strategies/index.md) — сколько держать воркер на вызов.
- [Circuit Breaker](../circuit-breaker/index.md) — как перестать вызывать отказавшую зависимость.
- [Fallback Patterns](../fallback-patterns/index.md) — что отдавать, когда отсек полон.
- [Load Shedding](../load-shedding/index.md) и [Backpressure](../backpressure/index.md) — перегрузка целиком.
- [Rate Limiting](../rate-limiting/index.md) — ограничение частоты, а не одновременности.
- [PHP Runtime](../../../languages/php/runtime/index.md) — `pm.max_children` и память.
- [Connection pooling](../../../databases/performance/connection-pooling/index.md) — пулы соединений с базой.

## Источники

- [PHP: FPM Configuration](https://www.php.net/manual/en/install.fpm.configuration.php)
- [nginx: ngx_http_upstream_module](https://nginx.org/en/docs/http/ngx_http_upstream_module.html)
- [Traefik v3.8: InFlightReq](https://doc.traefik.io/traefik/reference/routing-configuration/http/middlewares/inflightreq/)
- [Laravel 13.x: Cache — Concurrency Limiting](https://laravel.com/docs/13.x/cache#concurrency-limiting)
- [Laravel 13.x: Horizon — Balancing Strategies](https://laravel.com/docs/13.x/horizon#balancing-strategies)
- [Go: golang.org/x/sync/semaphore](https://pkg.go.dev/golang.org/x/sync/semaphore)
- [failsafe-go: Bulkhead](https://failsafe-go.dev/bulkhead/), [Policies](https://failsafe-go.dev/policies/)
- [Microsoft Azure Architecture Center: Bulkhead pattern](https://learn.microsoft.com/en-us/azure/architecture/patterns/bulkhead)
