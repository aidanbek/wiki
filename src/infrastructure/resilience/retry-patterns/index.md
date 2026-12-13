# Retry Patterns

Повтор исправляет кратковременный сбой: потерянный пакет, перезапуск пода, смену лидера. Он же превращает частичный
отказ в полный, если повторяют все клиенты сразу и на каждом уровне. Страница — о повторах синхронных вызовов между
сервисами: что повторять, с какой паузой, сколько раз и на каком уровне. Повторы сообщений в очередях разобраны в
[надёжной доставке RabbitMQ](../../message-queues/rabbitmq/reliability/index.md).

Сверено с документацией Laravel 13.x (и исходником `PendingRequest`), Go 1.27, failsafe-go, Traefik v3.8, nginx
(`ngx_http_proxy_module`), статьёй Amazon Builders' Library и главами Google SRE Book (декабрь 2026). Формулы jitter
сверены по вторичным источникам, см. примечание в разделе. Код на странице не запускался.

## Что можно повторять

Два условия: сбой временный и повтор не задвоит эффект.

| Результат вызова | Повторять | Условие |
|---|---|---|
| отказ в соединении, connect-таймаут | да | запрос не дошёл, безопасно для любого метода |
| таймаут ожидания ответа, обрыв соединения | только идемпотентные | неизвестно, выполнен ли запрос |
| 502, 503, 504 | только идемпотентные | учитывать `Retry-After` |
| 429 | да, после паузы | пауза из `Retry-After`; сразу — никогда |
| 500 | обычно нет | ошибка в коде повторится; допустима одна попытка для идемпотентных |
| 400, 401, 403, 404, 409, 422 | нет | ответ не изменится |
| ответ «перегружен, не повторять» | нет | сервер явно просит остановиться |

Идемпотентны по определению HTTP `GET`, `HEAD`, `PUT`, `DELETE`; `POST` и `PATCH` — нет (nginx по умолчанию не
передаёт следующему серверу запросы `POST`, `LOCK`, `PATCH`). Неидемпотентную операцию делают повторяемой ключом
идемпотентности: клиент передаёт один и тот же ключ во всех попытках, сервер хранит результат первой. Реализация —
в [Idempotency](../../../web-development/api-design/idempotency/index.md) и
[idempotent consumer](../../../distributed-systems/distributed-transactions/idempotent-consumer/index.md).

## Пауза между попытками: backoff и jitter

Экспоненциальная пауза без случайности синхронизирует клиентов: все, кто получил отказ в один момент, придут снова
через 100 мс, потом через 200, потом через 400 — тот же всплеск, только реже. Jitter размазывает их по интервалу.

Обозначения: `base` — начальная пауза, `cap` — потолок, `attempt` — номер повтора с нуля, `prev` — предыдущая пауза.

```text
exponential:   sleep = min(cap, base * 2^attempt)
full jitter:   sleep = random(0, min(cap, base * 2^attempt))
equal jitter:  half  = min(cap, base * 2^attempt) / 2
               sleep = half + random(0, half)
decorrelated:  sleep = min(cap, random(base, prev * 3))      prev₀ = base
```

Диапазоны при `base = 100 мс`, `cap = 2 с`:

| Повтор | exponential | full jitter | equal jitter | decorrelated |
|---|---|---|---|---|
| 1 | 100 мс | 0–100 мс | 50–100 мс | 100–300 мс |
| 2 | 200 мс | 0–200 мс | 100–200 мс | 100 мс – 3 × предыдущая |
| 3 | 400 мс | 0–400 мс | 200–400 мс | то же |
| 4 | 800 мс | 0–800 мс | 400–800 мс | то же |
| 6 и далее | 2 с | 0–2 с | 1–2 с | 100 мс – 2 с |

| Вариант | Когда брать |
|---|---|
| full jitter | по умолчанию: наименьшая суммарная нагрузка на сервер, средняя пауза вдвое меньше экспоненциальной |
| equal jitter | нужна гарантированная минимальная пауза (например, чтобы не повторить раньше, чем сменится лидер) |
| decorrelated | нет счётчика попыток: пауза считается от предыдущей; готовый вариант в phpredis (`backoff_algorithm`) |

Формулы и сравнение — из статьи Марка Брукера «Exponential Backoff and Jitter» (AWS Architecture Blog, 2015); текст
статьи открыть не удалось, формулы совпадают с её пересказами и реализациями.

Jitter нужен и там, где повторов нет: периодические задачи, запущенные по расписанию на всех подах в `:00`, дают
такой же синхронный всплеск. В Builders' Library для них советуют постоянное смещение на хост, чтобы всплески
повторялись предсказуемо и их было проще разбирать.

## Сколько попыток и общий дедлайн

Лимит попыток без лимита времени не ограничивает ожидание: 3 попытки с таймаутом 30 секунд — это полторы минуты.
Повторы должны помещаться в дедлайн операции:

```text
попытки × таймаут попытки + сумма пауз ≤ остаток дедлайна
```

Для синхронного пути запроса это обычно 2 попытки, редко 3: при бюджете 2 с и таймауте попытки 600 мс третья уже не
помещается (расчёт — в [Timeout Strategies](../timeout-strategies/index.md#Бюджет-дедлайна-по-цепочке)). Долгие
повторы — минуты и часы — уходят в очередь: воркер HTTP-запроса их ждать не должен.

## Retry storm: умножение по слоям

Повторы на каждом уровне перемножаются. Три уровня по три попытки — до 27 обращений к нижнему сервису на один
запрос пользователя.

| Где повторяют | Попыток | Запросов к базе на один запрос пользователя |
|---|---|---|
| только сервис, вызывающий базу | 3 | 3 |
| фронтенд × API × сервис | 3 × 3 × 3 | 27 |
| четыре попытки на трёх уровнях (пример Google SRE Book) | 4³ | 64 |
| три попытки на пяти уровнях (пример Builders' Library) | 3⁵ | 243 |

Перегруженный сервис получает кратно больше запросов именно тогда, когда не справляется с обычным потоком, и не
может восстановиться, пока клиенты не остановятся. Правила:

- **Повторяет один уровень** — тот, что непосредственно над отказавшей зависимостью. Остальные пробрасывают ошибку.
- **Сервер может запретить повтор.** Отказ из-за перегрузки возвращают отдельным признаком (заголовок или поле
  ошибки в [problem details](../../../web-development/api-design/problem-details/index.md)), и вызывающий не
  повторяет ни сам, ни выше по цепочке.
- **Лимит на запрос дополняют бюджетом на клиента.** Google SRE описывает оба: до трёх попыток на запрос и не
  больше 10 % повторов от числа запросов клиента; там же вариант «не больше 60 повторов в минуту на процесс».
  В AWS SDK это token bucket: повторы тратят токены, успешные вызовы их возвращают. Арифметика и реализация для
  воркеров очередей — в [бюджете повторов](../../message-queues/rabbitmq/reliability/index.md#Бюджет-повторов).
- **Счётчик бюджета должен быть общим.** В PHP-FPM у процесса нет памяти между запросами, бюджет ведут в Redis или
  APCu; в Go и Octane — в памяти процесса, то есть на под.
- **При полном отказе повторы останавливает [circuit breaker](../circuit-breaker/index.md)**, бюджет сглаживает
  частичный.

## Retry-After

Сервер сообщает, когда приходить снова: число секунд (`Retry-After: 5`) или дата
(`Retry-After: Wed, 21 Oct 2026 07:28:00 GMT`). Используется с 503 (сколько сервис будет недоступен), 429 (когда
можно прислать следующий запрос) и редиректами. Что делает клиент:

- ждёт не меньше указанного, добавляя jitter сверху: иначе все клиенты, получившие `Retry-After: 5`, вернутся
  одновременно;
- сравнивает паузу с остатком дедлайна: если не помещается, отдаёт ошибку сразу, а не ждёт;
- ограничивает значение сверху своим потолком: заголовок приходит от чужого сервиса.

Сервер, который сбрасывает нагрузку, подбирает значение так, чтобы успеть восстановиться, и сам разбрасывает его
между ответами (см. [load shedding](../load-shedding/index.md)).

## Laravel: Http::retry()

Сигнатура в Laravel 13:
`retry(array|int $times, Closure|int $sleepMilliseconds = 0, ?callable $when = null, bool $throw = true)`.

- `$times` — общее число попыток, а не повторов; массив задаёт паузы между ними: `retry([100, 200])`.
- `$sleepMilliseconds` — число или замыкание `(int $attempt, Exception $exception)`.
- Без `$when` повторяется любой неуспешный ответ, включая 4xx, и любая `ConnectionException`. Для вызовов с
  побочным эффектом это неверное поведение по умолчанию: условие задают всегда.
- После последней попытки бросается `RequestException`; с `throw: false` возвращается последний ответ.
  `ConnectionException` бросается в обоих случаях.
- `ConnectionException` покрывает и отказ в соединении, и таймаут ответа: по ней нельзя понять, дошёл ли запрос.
  Повторять по ней `POST` можно только с ключом идемпотентности.

```php
use Illuminate\Http\Client\ConnectionException;
use Illuminate\Http\Client\PendingRequest;
use Illuminate\Http\Client\RequestException;
use Illuminate\Support\Facades\Http;

$sleep = static function (int $attempt, Exception $exception): int {
    if ($exception instanceof RequestException) {
        $retryAfter = $exception->response->header('Retry-After');

        if (is_numeric($retryAfter)) {
            return (int) $retryAfter * 1000 + random_int(0, 100);
        }
    }

    return random_int(0, min(1000, 100 * 2 ** ($attempt - 1)));
};

$when = static function (Throwable $exception, PendingRequest $request): bool {
    if ($exception instanceof ConnectionException) {
        return true;
    }

    if (! $exception instanceof RequestException) {
        return false;
    }

    $retryAfter = $exception->response->header('Retry-After');

    if (is_numeric($retryAfter) && (int) $retryAfter > 1) {
        return false;
    }

    return in_array($exception->response->status(), [429, 502, 503, 504], true);
};

$response = Http::baseUrl(config('services.oms.url'))
    ->connectTimeout(0.2)
    ->timeout(0.6)
    ->retry(2, $sleep, $when, throw: false)
    ->get('/api/offers', ['ids' => $ids]);
```

Здесь две попытки, full jitter до 100 мс перед второй, `Retry-After` больше секунды считается причиной не
повторять. Клиент phpredis настраивается отдельно: в `config/database.php` есть `max_retries`,
`backoff_algorithm` (`decorrelated_jitter`, `equal_jitter`, `exponential`, `uniform`, `constant`), `backoff_base`
и `backoff_cap`.

Повторы заданий очереди — другой механизм (`#[Tries]`, `#[Backoff]`, `retryUntil()`), он описан в
[Retry-Mechanisms](../../async-processing/patterns/retry-mechanisms/index.md). HTTP-клиент внутри задания при этом
не должен повторять долго: слои перемножаются.

## Go

Общий дедлайн задаёт `ctx`, таймаут попытки — `client.Timeout`. Функция предназначена для идемпотентных запросов.

```go
package retry

import (
	"context"
	"fmt"
	"io"
	"math/rand/v2"
	"net/http"
	"strconv"
	"time"
)

const (
	attempts = 3
	base     = 100 * time.Millisecond
	maxDelay = time.Second
)

func Do(
	ctx context.Context,
	client *http.Client,
	build func(context.Context) (*http.Request, error),
) (*http.Response, error) {
	var lastErr error
	for attempt := range attempts {
		req, err := build(ctx)
		if err != nil {
			return nil, err
		}
		delay := rand.N(min(maxDelay, base<<attempt) + 1)
		resp, err := client.Do(req)
		switch {
		case err != nil:
			lastErr = err
		case !retryable(resp.StatusCode):
			return resp, nil
		default:
			lastErr = fmt.Errorf("upstream status %d", resp.StatusCode)
			if d, ok := retryAfter(resp); ok {
				delay = d + rand.N(100*time.Millisecond)
			}
			io.Copy(io.Discard, io.LimitReader(resp.Body, 64<<10))
			resp.Body.Close()
		}
		if attempt == attempts-1 {
			break
		}
		if deadline, ok := ctx.Deadline(); ok && time.Until(deadline) < delay {
			break
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(delay):
		}
	}
	return nil, lastErr
}

func retryable(code int) bool {
	return code == http.StatusTooManyRequests || code == http.StatusBadGateway ||
		code == http.StatusServiceUnavailable || code == http.StatusGatewayTimeout
}

func retryAfter(resp *http.Response) (time.Duration, bool) {
	seconds, err := strconv.Atoi(resp.Header.Get("Retry-After"))
	if err != nil || seconds < 0 {
		return 0, false
	}
	return time.Duration(seconds) * time.Second, true
}
```

Если пауза не помещается в остаток дедлайна, функция возвращает последнюю ошибку сразу. Тело неуспешного ответа
вычитывается и закрывается, иначе соединение не вернётся в пул.

Готовая реализация — failsafe-go. `failsafehttp.NewRetryPolicyBuilder()` распознаёт повторяемые ошибки и ответы
HTTP и учитывает `Retry-After`; политика подключается как `http.RoundTripper`:

```go
retryPolicy := failsafehttp.NewRetryPolicyBuilder().
	WithBackoff(100*time.Millisecond, time.Second).
	WithJitterFactor(.5).
	WithMaxRetries(2).
	Build()

client := &http.Client{
	Transport: failsafehttp.NewRoundTripper(http.DefaultTransport, retryPolicy),
	Timeout:   2 * time.Second,
}
```

`Client.Timeout` здесь ограничивает весь вызов вместе с повторами. По умолчанию политика failsafe-go допускает три
попытки без паузы между ними, поэтому backoff задают явно.

## Повторы на прокси

**Traefik**, middleware `retry`:

```yaml
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: retry-network
spec:
  retry:
    attempts: 2
    initialInterval: 100ms
```

| Опция | По умолчанию | Смысл |
|---|---|---|
| `attempts` | обязательна | сколько раз повторять запрос |
| `initialInterval` | 0 | первая пауза экспоненциального ряда; без неё повтор немедленный |
| `timeout` | 0 | сколько времени middleware может продолжать повторы |
| `status` | `[]` | коды ответа, по которым повторять, например `"500-599"` |
| `disableRetryOnNetworkError` | `false` | отключает повтор по сетевым ошибкам; тогда `status` обязателен |
| `retryNonIdempotentMethod` | `false` | разрешает повтор `POST`, `LOCK`, `PATCH` |
| `maxRequestBodyBytes` | 2MB | предел размера тела запроса; `-1` снимает его |

Без `status` повтор происходит только по сетевой ошибке, когда backend не ответил вовсе. Это безопасный минимум:
под, который завершается во время выкладки, перестаёт принимать соединения, и запрос уходит на другой.

**nginx**, `proxy_next_upstream` (для PHP-FPM — `fastcgi_next_upstream` с теми же значениями):

```nginx
location /api/ {
    proxy_pass http://oms_backend;
    proxy_connect_timeout 1s;
    proxy_read_timeout 5s;
    proxy_next_upstream error timeout http_502 http_503;
    proxy_next_upstream_tries 2;
    proxy_next_upstream_timeout 6s;
}
```

- Значение по умолчанию — `error timeout`; `proxy_next_upstream_tries` и `proxy_next_upstream_timeout` по умолчанию
  равны 0, то есть не ограничены. С `proxy_read_timeout 60s` зависший upstream даёт по минуте ожидания на каждый
  сервер группы.
- `timeout` включает таймаут чтения ответа: запрос мог быть выполнен. Неидемпотентные методы после отправки
  запроса следующему серверу не передаются, пока не указан `non_idempotent`.
- Передать запрос дальше можно, только пока клиенту ничего не отправлено.
- Повтор идёт на следующий сервер группы `upstream`. Если в группе один адрес (ClusterIP сервиса Kubernetes),
  повторять некуда.

Повторы на прокси умножаются на повторы в коде так же, как любые другие слои. Рабочее разделение: прокси повторяет
только то, что не дошло до backend'а (сетевые ошибки, отказ в соединении), всё остальное решает вызывающий код,
который знает про идемпотентность и дедлайн.

## Типичные ошибки

| Ошибка | Последствие | Что делать |
|---|---|---|
| `Http::retry(3, 100)` без `$when` | повторяются 4xx и неидемпотентные вызовы | условие повтора на каждый клиент |
| повтор `POST` по таймауту | двойное списание, два заказа | ключ идемпотентности или отказ от повтора |
| фиксированная пауза или backoff без jitter | синхронные волны запросов | full jitter |
| `sleep()` в воркере PHP-FPM на секунды | воркеры заняты ожиданием | короткие паузы в запросе, длинные — через очередь |
| `Retry-After` игнорируется | клиент попадает под блокировку лимитера | читать заголовок, ограничивать потолком |
| повторы не видны в метриках | перегрузка от повторов выглядит как рост трафика | счётчик повторов и доля от первичных вызовов |

## См. также

- [Timeout Strategies](../timeout-strategies/index.md) — таймаут попытки и бюджет дедлайна.
- [Circuit Breaker](../circuit-breaker/index.md) — остановка вызовов при устойчивом отказе.
- [Надёжная доставка в RabbitMQ](../../message-queues/rabbitmq/reliability/index.md) — повторы с задержкой, бюджет
  повторов, poison messages.
- [Retry-Mechanisms](../../async-processing/patterns/retry-mechanisms/index.md) — повторы в очередях: retry budget,
  DLQ.
- [Webhook Retry Logic](../../../web-development/webhooks/retry-logic/index.md) — повторная доставка webhook-событий.
- [Rate Limiting](../rate-limiting/index.md) — откуда берутся 429 и `Retry-After`.
- [Traefik](../../web-servers/traefik/index.md) — middlewares и маршрутизация.

## Источники

- [Amazon Builders' Library: Timeouts, retries, and backoff with jitter](https://builder.aws.com/content/3EumjoZascWd1oZiEgL8ORlv3qE/timeouts-retries-and-backoff-with-jitter)
- [Google SRE Book: Handling Overload](https://sre.google/sre-book/handling-overload/)
- [Google SRE Book: Addressing Cascading Failures](https://sre.google/sre-book/addressing-cascading-failures/)
- [MDN: Retry-After](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Retry-After)
- [Laravel 13.x: HTTP Client — Retries](https://laravel.com/docs/13.x/http-client#retries)
- [Laravel 13.x: Redis — Retry and Backoff Configuration](https://laravel.com/docs/13.x/redis)
- [laravel/framework 13.x: PendingRequest.php](https://github.com/laravel/framework/blob/13.x/src/Illuminate/Http/Client/PendingRequest.php)
- [failsafe-go: Retry](https://failsafe-go.dev/retry/), [HTTP Support](https://failsafe-go.dev/http/)
- [Traefik v3.8: Retry](https://doc.traefik.io/traefik/reference/routing-configuration/http/middlewares/retry/)
- [nginx: proxy_next_upstream](https://nginx.org/en/docs/http/ngx_http_proxy_module.html#proxy_next_upstream)
