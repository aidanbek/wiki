# Timeout Strategies

Таймаут ограничивает время, которое вызывающий готов ждать. Без него зависшая зависимость удерживает воркер PHP-FPM,
соединение с базой и память до тех пор, пока пул не кончится, и отказ одного сервиса становится отказом всех, кто его
вызывает. Здесь — как выбрать значение, какие таймауты действуют на запрос по пути от прокси до базы и как передавать
остаток времени дальше по цепочке.

Сверено с документацией PostgreSQL 19, Laravel 13.x (и исходником `PendingRequest`), Guzzle 7, Go 1.27, nginx
(`ngx_http_proxy_module`) и Traefik v3.8 (декабрь 2026). Код на странице не запускался.

## Какие бывают таймауты

| Вид | Что ограничивает | Что означает срабатывание |
|---|---|---|
| connect | установку TCP-соединения и TLS-рукопожатие | адресат недоступен или не принимает соединения; запрос не отправлен, повтор безопасен |
| read / idle | паузу между двумя чтениями ответа | адресат принял запрос и молчит; общая длительность при этом не ограничена |
| total | весь вызов: соединение, отправка, ожидание, чтение тела | вызов не уложился; выполнен ли он на той стороне — неизвестно |
| deadline | момент времени, общий для всей цепочки вызовов | запрос уже никому не нужен, работу можно бросать |

Таймаут на чтение не заменяет общий: ответ, который приходит по байту раз в 50 секунд, не нарушит
`proxy_read_timeout 60s` никогда. Ограничивать общее время должен клиент (`timeout` в Guzzle, `Client.Timeout` или
`context` в Go) либо сам сервис (`max_execution_time`, `statement_timeout`).

## Как выбрать значение

Нижняя граница берётся из распределения задержки зависимости, верхняя — из бюджета вызывающего.

**От перцентиля.** Выбирают допустимую долю ложных срабатываний и берут соответствующий перцентиль задержки
зависимости под обычной нагрузкой: 0,1 % ложных таймаутов — это p99.9. Такой способ описан в Amazon Builders' Library.
Если есть только p99, таймаут по нему будет обрывать 1 % исправных вызовов, поэтому к p99 добавляют запас и проверяют
по метрике долю таймаутов.

| Зависимость | p50 | p99 | p99.9 | Таймаут | Комментарий |
|---|---|---|---|---|---|
| `oms`, чтение офферов | 40 мс | 180 мс | 450 мс | 500 мс | p99.9 с небольшим запасом |
| поиск в Elasticsearch | 60 мс | 400 мс | 1,2 с | 800 мс | p99.9 не помещается в бюджет страницы: обрываем раньше и показываем fallback |
| платёжный провайдер | 300 мс | 2 с | 6 с | 8 с | вызов через интернет: к перцентилю прибавляется сетевой запас |
| запрос к PostgreSQL из web-роли | 3 мс | 60 мс | 300 мс | 2 с | страховка от «плохого плана», а не рабочий лимит |

Оговорки к способу:

- перцентиль меряется на стороне клиента и включает сеть, очередь перед зависимостью и установку соединения;
- если хвост короткий (p99.9 близок к p50), добавляют запас, иначе небольшое замедление даст массовые таймауты;
- таймаут, в который попадает установка нового TLS-соединения, срабатывает сразу после выкладки, когда соединений в
  пуле ещё нет; в Builders' Library это пример с таймаутом 20 мс;
- значение пересматривают, когда меняется задержка зависимости: таймаут — параметр, привязанный к метрике.

**От ёмкости пула.** Когда зависимость перестаёт отвечать, каждый вызов держит воркер до таймаута:

```text
занятые воркеры = RPS маршрута × таймаут
```

| RPS маршрута | Таймаут | Занято воркеров | Пул 40 воркеров |
|---|---|---|---|
| 50 | 30 с (значение по умолчанию в Laravel) | 1500 | исчерпан через 0,8 с |
| 50 | 2 с | 100 | исчерпан через 0,8 с, но освобождается через 2 с после восстановления |
| 50 | 0,5 с | 25 | выдерживает, остаётся 15 воркеров на остальные маршруты |

Если таймаут по перцентилю больше, чем позволяет пул или бюджет страницы, увеличивать его нельзя: зависимость убирают
из синхронного пути (очередь, кэш, [fallback](../fallback-patterns/index.md)) или изолируют
([bulkhead](../bulkhead/index.md)). Google SRE Book называет ошибкой дедлайны, которые на порядки больше средней
задержки: при зависании доли запросов такие дедлайны выедают все потоки.

**Connect отдельно.** Соединение внутри кластера устанавливается за миллисекунды, поэтому connect-таймаут ставят
намного меньше общего: ориентир 0,2–1 с внутри кластера и 1–3 с для внешних API. Срабатывание connect-таймаута —
единственный случай, когда вызов можно повторить без оглядки на идемпотентность.

## Таймауты по цепочке

Таймауты PHP, PHP-FPM и `fastcgi_*` в nginx с порядком срабатывания разобраны в
[PHP Runtime](../../../languages/php/runtime/index.md#Таймауты-php-fpm-и-nginx). Ниже — остальные уровни той же
цепочки.

| Уровень | Параметр | По умолчанию | Что считает |
|---|---|---|---|
| Traefik, вход | `entryPoints.<name>.transport.respondingTimeouts.readTimeout` | 60s | чтение всего запроса вместе с телом |
| | `…respondingTimeouts.writeTimeout` | 0 (нет) | от конца чтения заголовков запроса до конца записи ответа |
| | `…respondingTimeouts.idleTimeout` | 180s | простой keep-alive соединения |
| Traefik → backend | `serversTransport.forwardingTimeouts.dialTimeout` | 30s | установка соединения с backend |
| | `…forwardingTimeouts.responseHeaderTimeout` | 0 (нет) | ожидание заголовков ответа после отправки запроса |
| nginx → upstream | `proxy_connect_timeout` | 60s | установка соединения; обычно не может превышать 75 секунд |
| | `proxy_send_timeout`, `proxy_read_timeout` | 60s | пауза между двумя операциями записи или чтения |
| nginx → PHP-FPM, PHP | `fastcgi_*`, `request_terminate_timeout`, `max_execution_time` | — | см. ссылку выше |
| Laravel HTTP client | `connectTimeout()` | 10 с | установка соединения |
| | `timeout()` | 30 с | весь запрос; при превышении — `ConnectionException` |
| Guzzle без Laravel | `connect_timeout`, `timeout` | 0 | 0 — ждать без ограничения |
| | `read_timeout` | `default_socket_timeout` | чтение потокового тела |
| Go `http.Client` | `Timeout` | 0 (нет) | соединение, редиректы и чтение тела ответа |
| PostgreSQL | `statement_timeout` | 0 (нет) | один оператор от прихода команды до завершения |
| | `lock_timeout` | 0 (нет) | каждое отдельное ожидание блокировки |
| | `idle_in_transaction_session_timeout` | 0 (нет) | простой сессии внутри открытой транзакции |
| | `transaction_timeout` | 0 (нет) | вся транзакция, включая неявную из одного оператора |

Три вывода из таблицы. Ни Guzzle, ни Go, ни PostgreSQL по умолчанию не ограничивают время вовсе. Значения Laravel
(10 и 30 секунд) защищают от вечного зависания, но для вызова в синхронном пути запроса они на порядок больше нужного.
У Traefik по умолчанию нет ограничения на ответ backend'а (`responseHeaderTimeout` и `writeTimeout` равны нулю),
поэтому внешний предел в цепочке задают явно.

Порядок значений — изнутри наружу, каждый внешний уровень на несколько секунд больше внутреннего:

```text
connect < таймаут вызова < дедлайн запроса < max_execution_time < request_terminate_timeout
        < fastcgi_read_timeout < responseHeaderTimeout Traefik < таймаут клиента
```

## Таймауты PostgreSQL

| Параметр | От чего защищает | SQLSTATE | Что происходит |
|---|---|---|---|
| `statement_timeout` | запрос с плохим планом, забытый `WHERE` | `57014` | оператор отменяется, транзакция прервана |
| `lock_timeout` | очередь за блокировкой: DDL за длинной транзакцией, `SELECT … FOR UPDATE` | `55P03` | оператор отменяется |
| `idle_in_transaction_session_timeout` | транзакция, внутри которой приложение ушло в HTTP-вызов или упало | `25P03` | сессия завершается сервером |
| `transaction_timeout` | длинная транзакция из многих коротких операторов | `25P04` | сессия завершается сервером |

- `lock_timeout` имеет смысл только меньше `statement_timeout`: иначе первым всегда сработает второй.
- Если `transaction_timeout` меньше или равен `statement_timeout` или `idle_in_transaction_session_timeout`, более
  длинный из них не действует.
- Простаивающая транзакция держит блокировки и не даёт `VACUUM` убрать мёртвые версии строк, видимые только ей;
  подробнее — в [MVCC](../../../databases/relational/postgres/mvcc/index.md) и
  [блокировках](../../../databases/relational/postgres/locks/index.md). Типичная причина в Laravel — HTTP-вызов или
  отправка в очередь внутри `DB::transaction()`.
- Документация не рекомендует задавать `statement_timeout`, `lock_timeout` и `transaction_timeout` в
  `postgresql.conf`: значение подействует на все сессии, включая миграции, `pg_dump` и обслуживание.

Значения задают на роль: у web-запросов, воркеров очередей и отчётов разные пределы.

```sql
ALTER ROLE shop_web SET statement_timeout = '2s';
ALTER ROLE shop_web SET lock_timeout = '1s';
ALTER ROLE shop_web SET idle_in_transaction_session_timeout = '10s';
ALTER ROLE shop_web SET transaction_timeout = '15s';

ALTER ROLE shop_worker SET statement_timeout = '30s';
ALTER ROLE shop_worker SET idle_in_transaction_session_timeout = '60s';

ALTER ROLE shop_report SET statement_timeout = '5min';
```

Для отдельной операции значение меняют внутри транзакции. `SET LOCAL` действует до её конца и не ломается в
transaction pooling PgBouncer, в отличие от сессионного `SET` (см.
[connection pooling](../../../databases/performance/connection-pooling/index.md)):

```php
DB::transaction(function () use ($orderId): void {
    DB::select("select set_config('lock_timeout', ?, true)", ['500ms']);
    DB::select("select set_config('statement_timeout', ?, true)", ['800ms']);

    $order = Order::query()->lockForUpdate()->findOrFail($orderId);
    $order->markPaid();
});
```

Миграция с `ALTER TABLE` без `lock_timeout` встаёт в очередь за длинной транзакцией и блокирует все запросы к
таблице, пришедшие после неё:

```sql
BEGIN;
SET LOCAL lock_timeout = '3s';
ALTER TABLE orders ADD COLUMN delivery_note text;
COMMIT;
```

## Guzzle и Laravel HTTP client

Laravel оборачивает Guzzle и в конструкторе `PendingRequest` выставляет `connect_timeout = 10`, `timeout = 30`,
`http_errors = false`. Оба метода принимают `int|float`, то есть доли секунды.

```php
$response = Http::baseUrl(config('services.oms.url'))
    ->connectTimeout(0.2)
    ->timeout(0.6)
    ->get('/api/offers', ['ids' => $ids]);
```

Клиент Guzzle, созданный напрямую, ждёт без ограничения, пока таймауты не заданы явно:

```php
$client = new GuzzleHttp\Client([
    'base_uri' => 'https://pay.example.com',
    'connect_timeout' => 1.0,
    'timeout' => 8.0,
]);
```

Чтобы таймауты не разъезжались по коду, клиент каждой зависимости описывают один раз — макросом или классом-клиентом
с именованными значениями из конфига — и запрещают голый `Http::get()` правилом статанализа.

## Бюджет дедлайна по цепочке

Отдельные таймауты не складываются в гарантию: три последовательных вызова по 2 секунды дают до 6 секунд. Бюджет
считают от дедлайна входящего запроса.

Пример: страница корзины, `main-backend` вызывает `oms`, тот ходит в свою базу. Цель — ответ за 2 секунды.

| Шаг | Отведено | Остаток бюджета после шага |
|---|---|---|
| дедлайн запроса в `main-backend` | 2000 мс | 2000 мс |
| запросы `main-backend` в PostgreSQL (`statement_timeout` 800 мс, обычно 30 мс) | 300 мс | 1700 мс |
| вызов `oms`, первая попытка: connect 200 мс, total 600 мс | 600 мс | 1100 мс |
| пауза перед повтором (full jitter, не больше 100 мс) | 100 мс | 1000 мс |
| вызов `oms`, вторая попытка | 600 мс | 400 мс |
| сборка ответа и резерв | 400 мс | 0 |

Внутри `oms` тот же расчёт от полученных 600 мс: 50 мс резерва на сеть, `statement_timeout` 400 мс, 150 мс на
остальное. Предохранители снаружи стоят выше: `max_execution_time = 25`, `request_terminate_timeout = 30s`,
`fastcgi_read_timeout 35s`, `responseHeaderTimeout: 40s` в Traefik. Они рассчитаны на самый долгий легитимный
маршрут пула, а бюджет в 2 секунды обеспечивают таймауты вызовов.

Правило для каждого исходящего вызова:

```text
таймаут вызова = min(собственный таймаут зависимости, остаток дедлайна − резерв)
```

Если остаток меньше резерва, вызов не делают вовсе: результат не успеет дойти до клиента. В Google SRE Book тот же
расчёт: сервер A с дедлайном 30 с тратит 7 с и отдаёт B 23 с, B тратит 4 с и отдаёт C 19 с.

## Распространение дедлайна

В gRPC дедлайн передаётся протоколом. В HTTP стандартного заголовка нет, поэтому сервисы договариваются о своём.
Передавать можно момент времени или остаток: момент требует синхронных часов, остаток не учитывает время в сети и в
очереди перед получателем. Между сервисами одного кластера проще остаток в миллисекундах с вычетом резерва.

Go: дедлайн живёт в `context`, дочерний контекст не может продлить родительский.

```go
package deadline

import (
	"context"
	"net/http"
	"strconv"
	"time"
)

const Header = "X-Request-Timeout-Ms"

func Middleware(def, reserve time.Duration, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		budget := def
		if ms, err := strconv.ParseInt(r.Header.Get(Header), 10, 64); err == nil && ms > 0 {
			if d := time.Duration(ms)*time.Millisecond - reserve; d < budget {
				budget = d
			}
		}
		if budget <= 0 {
			http.Error(w, "deadline exceeded", http.StatusGatewayTimeout)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), budget)
		defer cancel()
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

func NewRequest(ctx context.Context, method, url string, perCall time.Duration) (*http.Request, context.CancelFunc, error) {
	ctx, cancel := context.WithTimeout(ctx, perCall)
	req, err := http.NewRequestWithContext(ctx, method, url, nil)
	if err != nil {
		cancel()
		return nil, nil, err
	}
	if dl, ok := ctx.Deadline(); ok {
		req.Header.Set(Header, strconv.FormatInt(time.Until(dl).Milliseconds(), 10))
	}
	return req, cancel, nil
}
```

Тот же `ctx` передают в `db.QueryContext` и в клиент Redis: истечение дедлайна прерывает все ожидания разом, а
`ctx.Err()` возвращает `context.DeadlineExceeded`. `http.Client.Timeout` при этом остаётся страховкой для вызовов,
куда контекст с дедлайном не дошёл.

PHP: отмены нет, дедлайн можно только учитывать при выборе таймаута очередного вызова. Объект дедлайна привязывают
к запросу; в Octane воркер живёт между запросами, поэтому привязка должна быть `scoped`, а не `singleton`.

```php
final class Deadline
{
    private function __construct(private readonly float $at) {}

    public static function after(float $seconds): self
    {
        return new self(hrtime(true) / 1e9 + $seconds);
    }

    public function remaining(): float
    {
        return max(0.0, $this->at - hrtime(true) / 1e9);
    }

    public function timeoutFor(float $perCall, float $reserve = 0.05): float
    {
        $left = $this->remaining() - $reserve;

        if ($left <= 0) {
            throw new DeadlineExceededException();
        }

        return min($perCall, $left);
    }
}
```

```php
$this->app->scoped(Deadline::class, function (Application $app): Deadline {
    $ms = (int) $app->make('request')->header('X-Request-Timeout-Ms', '0');

    return Deadline::after($ms > 0 ? min(2.0, $ms / 1000 - 0.05) : 2.0);
});
```

```php
$timeout = $deadline->timeoutFor(0.6);

$response = Http::baseUrl(config('services.oms.url'))
    ->connectTimeout(0.2)
    ->timeout($timeout)
    ->withHeaders(['X-Request-Timeout-Ms' => (int) ($timeout * 1000)])
    ->get('/api/offers', ['ids' => $ids]);
```

Отсчёт начинается в момент первого обращения к `Deadline`, поэтому его разрешают из контейнера в первом middleware.
`DeadlineExceededException` — собственный класс приложения; обработчик исключений превращает его в 504.

## Типичные ошибки

| Ошибка | Что происходит | Что делать |
|---|---|---|
| таймаут клиента не задан (Guzzle, Go) | воркер висит до `request_terminate_timeout` | явный `timeout` и `connect_timeout` у каждого клиента |
| внешний таймаут меньше внутреннего | клиент получил 504, сервер продолжает работу впустую | порядок «изнутри наружу», см. цепочку выше |
| один таймаут на все вызовы зависимости | быстрые методы ждут столько же, сколько отчёт | значение на метод или группу методов |
| повторы без общего дедлайна | 3 попытки × 30 с = 90 с ожидания | дедлайн на операцию, см. [retry](../retry-patterns/index.md) |
| HTTP-вызов внутри транзакции | блокировки удерживаются на время чужого таймаута | вызов до или после транзакции, `idle_in_transaction_session_timeout` как страховка |
| таймаут обработан как «не выполнено» | повтор задваивает операцию, которая на той стороне прошла | ключ идемпотентности, сверка статуса |
| таймаут увеличили, чтобы убрать ошибки | ошибок меньше, воркеров при сбое не хватает | искать причину задержки, выносить вызов из синхронного пути |

## См. также

- [PHP Runtime](../../../languages/php/runtime/index.md) — таймауты PHP, PHP-FPM и nginx, `pm.max_children`.
- [Retry Patterns](../retry-patterns/index.md) — повторы в пределах дедлайна.
- [Circuit Breaker](../circuit-breaker/index.md) — когда таймауты срабатывают подряд.
- [Traefik](../../web-servers/traefik/index.md) — entrypoints и middlewares.
- [Блокировки PostgreSQL](../../../databases/relational/postgres/locks/index.md) — очередь блокировок и `lock_timeout`.
- [Tail latency](../../../fundamentals/performance/tail-latency/index.md) — откуда берётся хвост распределения.

## Источники

- [PostgreSQL 19: Client Connection Defaults](https://www.postgresql.org/docs/current/runtime-config-client.html)
- [PostgreSQL 19: Error Codes](https://www.postgresql.org/docs/current/errcodes-appendix.html)
- [Laravel 13.x: HTTP Client](https://laravel.com/docs/13.x/http-client)
- [laravel/framework 13.x: PendingRequest.php](https://github.com/laravel/framework/blob/13.x/src/Illuminate/Http/Client/PendingRequest.php)
- [Guzzle 7: Request Options](https://docs.guzzlephp.org/en/stable/request-options.html)
- [Go: package context](https://pkg.go.dev/context), [package net/http](https://pkg.go.dev/net/http)
- [nginx: ngx_http_proxy_module](https://nginx.org/en/docs/http/ngx_http_proxy_module.html)
- [Traefik v3.8: EntryPoints](https://doc.traefik.io/traefik/reference/install-configuration/entrypoints/),
  [ServersTransport](https://doc.traefik.io/traefik/reference/routing-configuration/http/load-balancing/serverstransport/)
- [Amazon Builders' Library: Timeouts, retries, and backoff with jitter](https://builder.aws.com/content/3EumjoZascWd1oZiEgL8ORlv3qE/timeouts-retries-and-backoff-with-jitter)
- [Google SRE Book: Addressing Cascading Failures](https://sre.google/sre-book/addressing-cascading-failures/)
