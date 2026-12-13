# Circuit Breaker

Circuit breaker прекращает вызовы к зависимости, которая устойчиво отказывает: вызывающий сразу получает ошибку или
[fallback](../fallback-patterns/index.md), а не ждёт таймаута, и не добивает перегруженный сервис повторами. Здесь —
параметры и их подбор, на что вешать breaker и что считать ошибкой, общее состояние для PHP-FPM, библиотеки PHP и Go,
breaker в Traefik и метрики.

Сверено с документацией sony/gobreaker v2.4.0, failsafe-go v0.9.8, ackintosh/ganesha 4.0.0, Traefik v3.8 и nginx
(`ngx_http_upstream_module`) (декабрь 2026). Код на странице не запускался.

## Состояния

| Состояние | Что происходит с вызовами | Переход |
|---|---|---|
| Closed | проходят, результаты считаются в окне | доля ошибок в окне выше порога при достаточном числе вызовов → Open |
| Open | отклоняются сразу, зависимость не вызывается | прошло время Open → Half-Open |
| Half-Open | проходят несколько пробных, остальные отклоняются | пробы успешны → Closed; хотя бы одна неуспешна → Open |

В Half-Open breaker пропускает ограниченное число проб, а не весь поток: зависимость, которая только поднялась, иначе
сразу получит накопившуюся нагрузку и снова упадёт. Traefik вместо Half-Open линейно наращивает долю трафика (см.
ниже).

## Параметры

| Параметр | Что задаёт | Ориентир для синхронного вызова |
|---|---|---|
| порог доли ошибок | при какой доле неуспешных вызовов в окне размыкать | 50 % |
| минимальное число вызовов | меньше этого в окне — не размыкать, как бы ни было плохо | 20 |
| окно | за какой период или за сколько последних вызовов считать долю | 10–30 с, скользящее |
| время Open | сколько отклонять вызовы до первой пробы | 5–30 с |
| пробы в Half-Open | сколько вызовов пропустить для проверки | 1–5 |
| порог успеха | сколько проб должно пройти, чтобы замкнуть | равен числу проб |

Как параметры зависят друг от друга:

- **Порог по числу подряд неудач** (по умолчанию в gobreaker — больше 5 подряд, в failsafe-go — одна неудача) прост,
  но чувствителен к частоте: при 500 RPS пять ошибок подряд случаются и у здоровой зависимости, при 1 RPS их
  придётся ждать пять секунд. Доля в окне с минимальным числом вызовов ведёт себя одинаково на любом трафике.
- **Минимальное число вызовов** защищает от размыкания по двум ошибкам из трёх ночью. Обратная сторона: маршрут с
  3 RPS при окне 5 с набирает 15 вызовов и не разомкнётся никогда. Окно выбирают так, чтобы в нём при обычном трафике
  было в несколько раз больше вызовов, чем минимум.
- **Фиксированное окно** обнуляется на границе: всплеск ошибок, разрезанный границей пополам, не наберёт порога.
  Скользящее окно из корзин (6 корзин по 5 с) этого лишено.
- **Время Open** — не время восстановления зависимости, а интервал между пробами. Короткое (5 с) быстро замечает
  восстановление; длинное нужно, если сама проба дорогая. Фиксированное время у многих клиентов одновременно даёт
  синхронные пробы; часть библиотек позволяет задать время функцией (`WithDelayFunc` в failsafe-go).
- **Медленный вызов** как отказ: breaker видит ошибку, только когда вызов закончился. Без
  [таймаута](../timeout-strategies/index.md) зависшая зависимость не даёт ни одной ошибки, пока не кончатся
  воркеры.

Пример расчёта. `main-backend` вызывает `oms` с 40 RPS, окно 30 с из 6 корзин, минимум 20 вызовов, порог 50 %, Open
15 с. При полном отказе `oms` с таймаутом 0,6 с breaker разомкнётся после первых 20 неудачных вызовов — примерно за
0,5 с. Дальше вызовов в `oms` нет, раз в 15 с уходит одна проба; воркеры PHP-FPM заняты не 40 × 0,6 = 24 штуки, а
только пробой.

## На что вешать

Breaker ставят на **зависимость** — сервис или хост, который отказывает целиком: `oms`, платёжный провайдер,
Elasticsearch. Отдельный breaker на каждый эндпоинт зависимости набирает мало вызовов в окне и размыкается позже;
один breaker на всё приложение размыкается из-за одной зависимости для всех.

| Ключ breaker'а | Когда уместен |
|---|---|
| хост или сервис | по умолчанию; так работают Ganesha с Guzzle (имя хоста) и большинство примеров |
| сервис + группа методов | у зависимости есть тяжёлые методы с другим профилем отказа: отчёт падает по таймауту, чтение работает |
| сервис + арендатор или регион | отказывает часть: один продавец с битым прайсом, один регион провайдера |
| под или инстанс | нет смысла на клиенте: за ClusterIP Kubernetes поды не видны; отсев плохих экземпляров — работа балансировщика |

Последняя строка важна для Kubernetes. Если из десяти подов `oms` сломан один, вызывающий видит 10 % ошибок, и
breaker на сервис справедливо не размыкается. Исключать сломанный под должны readiness probe (см.
[pod lifecycle](../../containerization/k8s/pod-lifecycle/index.md)) и балансировщик: у nginx `max_fails` и
`fail_timeout` (по умолчанию 1 и 10 с) выводят из ротации отдельный сервер группы, но при одном сервере в группе
игнорируются.

## Что считать ошибкой

| Результат вызова | Ошибка для breaker'а | Почему |
|---|---|---|
| отказ в соединении, connect-таймаут, DNS | да | зависимость недоступна |
| таймаут ответа | да | главный признак перегрузки |
| 502, 503, 504 | да | зависимость или её прокси не справляется |
| 500 | обычно да | исключение на той стороне; если 500 отдаётся на конкретные данные — не считать |
| 429 | нет | лимит, а не отказ; обрабатывается по `Retry-After` в [retry](../retry-patterns/index.md) |
| 400, 404, 409, 422 | нет | ошибка вызывающего или бизнес-отказ; зависимость исправна |
| отказ из-за самого breaker'а или bulkhead | нет | иначе breaker считает собственные отказы |
| отмена вызывающим (клиент ушёл, `context.Canceled`) | нет | зависимость ни при чём |

Правило: ошибка — то, что говорит о состоянии зависимости, а не запроса. Если валидационные 422 считать отказом,
один клиент с кривыми данными разомкнёт breaker для всех.

## Вместе с timeout и retry

Порядок обёрток снаружи внутрь, как рекомендует failsafe-go: fallback → retry → circuit breaker → bulkhead →
timeout. Отсюда:

- **Breaker считает каждую попытку**, а не итог операции с повторами: три неудачные попытки — три ошибки в окне.
- **Отказ breaker'а не повторяют.** В failsafe-go политика повтора по умолчанию обрабатывает любую ошибку,
  включая `circuitbreaker.ErrOpen`, поэтому её исключают явно; в Laravel — условием `$when` в `retry()`.
- **Таймаут внутри breaker'а** превращает зависание в ошибку, которую breaker посчитает.
- **Общий дедлайн** снаружи всего: открытый breaker отвечает мгновенно, но повторы с паузами до него — нет. Расчёт —
  в [бюджете дедлайна](../timeout-strategies/index.md#Бюджет-дедлайна-по-цепочке).

Breaker и бюджет повторов решают разные задачи: бюджет ограничивает долю повторов при частичном отказе, breaker
убирает и первые попытки при полном.

## PHP-FPM: где хранить состояние

Процесс PHP-FPM не помнит ничего между запросами, а воркеры одного пула не делят память. Breaker в переменной
процесса бесполезен: каждый из 40 воркеров учится заново и перезапускается после `pm.max_requests`.

| Хранилище | Область | Цена вызова | Когда выбирать |
|---|---|---|---|
| память процесса | один запрос | — | никогда в FPM; в Octane и Go — на воркер или под |
| APCu | все воркеры одного master'а, то есть под | микросекунды | много подов, достаточно, чтобы каждый под размыкался сам |
| Redis | все поды всех сервисов | сетевой вызов, доли миллисекунды | мало подов или нужно размыкать согласованно |

APCu на 10 подах — это 10 независимых breaker'ов, и каждому нужно набрать минимум вызовов из своей десятой части
трафика; документация Ganesha советует для APCu снижать пороги. Redis даёт одно состояние, но сам становится
зависимостью: при его недоступности breaker должен пропускать вызовы (fail open), а не отклонять всё.

Состояние в Redis раскладывается на ключи (пример для зависимости `oms`, окно 30 с из корзин по 5 с, Open 15 с):

| Ключ | Тип и TTL | Что означает |
|---|---|---|
| `cb:oms:b:{номер корзины}` | hash с полями `ok` и `fail`, TTL 35 с | счётчики окна в Closed |
| `cb:oms:open` | строка, TTL 15 с | есть ключ — Open |
| `cb:oms:half` | строка, TTL с запасом (сутки) | есть `half`, нет `open` — Half-Open |
| `cb:oms:probe` | строка, `SET NX`, TTL 15 с | процесс, записавший ключ, делает пробу |

Гонки, которые эта схема закрывает:

- **Счётчики** — атомарный `HINCRBY` в корзину текущего интервала, а не «прочитать, прибавить, записать»:

  ```php
  $bucket = 'cb:oms:b:' . intdiv(time(), 5);
  $redis->multi()->hIncrBy($bucket, 'fail', 1)->expire($bucket, 35)->exec();
  ```

- **Проба в Half-Open** — несколько воркеров одновременно видят, что `open` истёк, и все идут в зависимость. Пробу
  делает только тот, кто записал ключ; TTL освобождает его, даже если процесс умер посреди пробы:

  ```php
  $isProbe = (bool) $redis->set('cb:oms:probe', '1', ['nx', 'ex' => 15]);
  ```

- **Размыкание** — `SET cb:oms:open 1 EX 15` и `SET cb:oms:half 1 EX 86400` в одной транзакции; одновременная запись
  из двух процессов безвредна.

На ошибку в Closed процесс читает все корзины окна одним pipeline (`HMGET` по шести ключам) и сравнивает долю с
порогом. Успешная проба удаляет `half`, `probe` и корзины; неудачная снова пишет `open`. Любое исключение Redis —
вызов пропускается. Клиент phpredis в Laravel — `Redis::connection()->client()`.

**Готовая библиотека — Ganesha** (`ackintosh/ganesha`, PHP 8.1+). Стратегия `Rate` с параметрами `timeWindow`,
`failureRateThreshold` (в процентах), `minimumRequests`, `intervalToHalfOpen`; хранилища APCu, Redis (phpredis или
Predis), Memcached, MongoDB. Middleware для Guzzle по умолчанию ведёт breaker на хост запроса и при открытой цепи
бросает `Ackintosh\Ganesha\Exception\RejectedException`.

```php
use Ackintosh\Ganesha\Builder;
use Ackintosh\Ganesha\GuzzleMiddleware;
use Ackintosh\Ganesha\GuzzleMiddleware\FailureDetectorInterface;
use Ackintosh\Ganesha\Storage\Adapter\Redis as RedisAdapter;
use Psr\Http\Message\ResponseInterface;

final class ServerErrorDetector implements FailureDetectorInterface
{
    public function isFailureResponse(ResponseInterface $response): bool
    {
        return $response->getStatusCode() >= 500;
    }
}

$ganesha = Builder::withRateStrategy()
    ->adapter(new RedisAdapter(Redis::connection()->client()))
    ->timeWindow(30)
    ->failureRateThreshold(50)
    ->minimumRequests(20)
    ->intervalToHalfOpen(15)
    ->build();

$response = Http::withMiddleware(new GuzzleMiddleware($ganesha, failureDetector: new ServerErrorDetector()))
    ->baseUrl(config('services.oms.url'))
    ->timeout(0.6)
    ->get('/api/offers', ['ids' => $ids]);
```

Сам объект `$ganesha` регистрируют в контейнере как singleton. События `Ganesha::EVENT_TRIPPED`,
`EVENT_CALMED_DOWN` и `EVENT_STORAGE_ERROR` приходят в `$ganesha->subscribe()` — их отправляют в логи и метрики.

## Go

В Go состояние живёт в памяти процесса, то есть на под. **sony/gobreaker v2** — дженерик-API:

```go
cb := gobreaker.NewCircuitBreaker[*http.Response](gobreaker.Settings{
	Name:         "oms",
	MaxRequests:  3,
	Interval:     30 * time.Second,
	BucketPeriod: 5 * time.Second,
	Timeout:      15 * time.Second,
	ReadyToTrip: func(c gobreaker.Counts) bool {
		return c.Requests >= 20 && float64(c.TotalFailures) >= 0.5*float64(c.Requests)
	},
	IsExcluded: func(err error) bool {
		return errors.Is(err, context.Canceled)
	},
	OnStateChange: func(name string, from, to gobreaker.State) {
		breakerState.WithLabelValues(name).Set(float64(to))
	},
})

resp, err := cb.Execute(func() (*http.Response, error) {
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode >= 500 {
		resp.Body.Close()
		return nil, fmt.Errorf("oms: status %d", resp.StatusCode)
	}
	return resp, nil
})
if errors.Is(err, gobreaker.ErrOpenState) || errors.Is(err, gobreaker.ErrTooManyRequests) {
	return offersFromCache(ids), nil
}
```

Значения по умолчанию: `Timeout` 60 с, `MaxRequests` 1, `ReadyToTrip` — больше 5 неудач подряд, `Interval` 0
(счётчики в Closed не сбрасываются). `BucketPeriod` включает скользящее окно, `Interval` выравнивается до кратного
ему. Счётчики сбрасываются при каждой смене состояния. `ErrTooManyRequests` — отказ сверх `MaxRequests` в Half-Open.

С v2.1.0 есть `NewDistributedCircuitBreaker[T](store, settings)` с общим состоянием в `SharedDataStore`; пакет
`github.com/sony/gobreaker/v2/redis` даёт `NewStore(addr)` и `NewStoreFromClient(client)` поверх go-redis v9.

**failsafe-go** собирает breaker с повтором и таймаутом в одну цепочку:

```go
breaker := circuitbreaker.NewBuilder[*http.Response]().
	HandleIf(func(resp *http.Response, err error) bool {
		return err != nil || resp.StatusCode >= 500
	}).
	WithFailureRateThreshold(.5, 20, 30*time.Second).
	WithDelay(15 * time.Second).
	WithSuccessThreshold(3).
	Build()

retryPolicy := failsafehttp.NewRetryPolicyBuilder().
	AbortOnErrors(circuitbreaker.ErrOpen).
	WithBackoff(100*time.Millisecond, time.Second).
	WithMaxRetries(2).
	Build()

timeoutPolicy := timeout.New[*http.Response](600 * time.Millisecond)

client := &http.Client{
	Transport: failsafehttp.NewRoundTripper(http.DefaultTransport, retryPolicy, breaker, timeoutPolicy),
}
```

`WithFailureRateThreshold(rate, minExecutions, period)` — порог по времени: окно делится на 10 корзин. По умолчанию
breaker failsafe-go размыкается после одной неудачи и ждёт минуту до пробы. Ответ 5xx — не ошибка Go, поэтому
условие неудачи задаётся в `HandleIf`. Политики в `NewRoundTripper` перечисляются снаружи внутрь.

## Traefik: middleware circuitBreaker

Breaker на прокси защищает backend от всех клиентов сразу и ничего не знает о fallback конкретного вызова.

```yaml
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: oms-breaker
spec:
  circuitBreaker:
    expression: NetworkErrorRatio() > 0.30 || ResponseCodeRatio(500, 600, 0, 600) > 0.25
    checkPeriod: 1s
    fallbackDuration: 15s
    recoveryDuration: 30s
    responseCode: 503
```

| Опция | По умолчанию | Смысл |
|---|---|---|
| `expression` | — | условие размыкания |
| `checkPeriod` | 100ms | как часто проверять условие в Closed |
| `fallbackDuration` | 10s | сколько отвечать `responseCode` в Open |
| `recoveryDuration` | 10s | сколько длится восстановление |
| `responseCode` | 503 | код ответа, пока цепь разомкнута |

Функции выражения: `NetworkErrorRatio()`, `ResponseCodeRatio(from, to, dividedByFrom, dividedByTo)` (диапазоны
полуоткрытые, при нулевом знаменателе 0), `LatencyAtQuantileMS(50.0)` (квантиль обязательно с `.0`),
`RequestThreshold()`; операторы сравнения, `&&` и `||`.

Особенности:

- **Состояние своё у каждого роутера** и не общее между репликами Traefik.
- **Вместо Half-Open — Recovering:** трафик к сервису линейно растёт в течение `recoveryDuration`; при сбое цепь
  снова размыкается.
- **Видит только то, что после него в цепочке middleware.** В списке middleware его ставят после `retry`: тогда
  каждая попытка доходит до breaker'а, а не только итог повторов.
- **Нет минимального числа вызовов в выражении по умолчанию**: при малом трафике одна ошибка из двух даёт долю 0,5;
  условие дополняют через `RequestThreshold()`.
- Клиент, получивший 503 от Traefik, должен считать его отказом зависимости и не повторять сразу.

## Метрики и алерты

Библиотеки отдают события, метрики заводят сами. Минимальный набор (имена свои):

| Метрика | Тип | Метки |
|---|---|---|
| `circuit_breaker_state` | gauge: 0 closed, 1 open, 2 half-open | `name` |
| `circuit_breaker_transitions_total` | counter | `name`, `to` |
| `circuit_breaker_calls_total` | counter | `name`, `result`: `success`, `failure`, `rejected` |

```promql
sum by (name) (rate(circuit_breaker_calls_total{result="rejected"}[5m]))
  / sum by (name) (rate(circuit_breaker_calls_total[5m]))
```

```yaml
- alert: CircuitBreakerOpen
  expr: max by (name) (circuit_breaker_state) == 1
  for: 2m
  labels:
    severity: warning
- alert: CircuitBreakerFlapping
  expr: sum by (name) (increase(circuit_breaker_transitions_total{to="open"}[15m])) > 5
  labels:
    severity: warning
```

Открытый breaker — симптом проблемы зависимости, и алерт на него дублирует алерт владельца зависимости. Полезнее
алерт на долю `rejected` в пользовательском SLO: сколько запросов ушло в fallback. Частое переключение
(flapping) говорит о пороге, близком к обычной доле ошибок, или о слишком коротком окне. Правила алертов — в
[alerting](../../observability/alerting/index.md).

## Типичные ошибки

| Ошибка | Что происходит | Что делать |
|---|---|---|
| breaker в памяти процесса PHP-FPM | не размыкается никогда | APCu или Redis |
| 4xx считаются отказом | один клиент размыкает breaker для всех | считать сетевые ошибки, таймауты и 5xx |
| нет минимума вызовов | ночью две ошибки из трёх размыкают цепь | минимум и окно под реальный трафик |
| нет таймаута у вызова | зависание не даёт ошибок, воркеры кончаются | таймаут внутри breaker'а |
| `ErrOpen` повторяется | повторы сжигают дедлайн впустую | исключить отказ breaker'а из условий повтора |
| все воркеры пробуют в Half-Open | восстановившаяся зависимость падает снова | проба через `SET NX` с TTL |
| при недоступном Redis всё отклоняется | отказ хранилища breaker'а — общий отказ | fail open и алерт на ошибки хранилища |
| breaker без fallback | пользователь получает ту же ошибку, только быстрее | решить, что отдавать в Open |

## См. также

- [Timeout Strategies](../timeout-strategies/index.md) — таймаут попытки и бюджет дедлайна.
- [Retry Patterns](../retry-patterns/index.md) — повторы, бюджет повторов, умножение по слоям.
- [Fallback Patterns](../fallback-patterns/index.md) — что отдавать, пока цепь разомкнута.
- [Bulkhead](../bulkhead/index.md) — изоляция пулов, чтобы медленная зависимость не забрала все воркеры.
- [Load Shedding](../load-shedding/index.md) — защита со стороны перегруженного сервиса.
- [Pod lifecycle](../../containerization/k8s/pod-lifecycle/index.md) — readiness probe вместо breaker'а на под.
- [Traefik](../../web-servers/traefik/index.md) — middlewares и маршрутизация.
- [Redis в Laravel](../../../databases/nosql/key-value/redis/laravel/index.md) — подключение и phpredis.

## Источники

- [sony/gobreaker v2](https://pkg.go.dev/github.com/sony/gobreaker/v2),
  [пакет redis](https://pkg.go.dev/github.com/sony/gobreaker/v2/redis)
- [failsafe-go: Circuit Breaker](https://failsafe-go.dev/circuit-breaker/),
  [Policies](https://failsafe-go.dev/policies/), [HTTP Support](https://failsafe-go.dev/http/)
- [ackintosh/ganesha](https://github.com/ackintosh/ganesha)
- [Traefik v3.8: CircuitBreaker](https://doc.traefik.io/traefik/reference/routing-configuration/http/middlewares/circuitbreaker/)
- [nginx: ngx_http_upstream_module](https://nginx.org/en/docs/http/ngx_http_upstream_module.html)
- [Martin Fowler: CircuitBreaker](https://martinfowler.com/bliki/CircuitBreaker.html)
- [Google SRE Book: Addressing Cascading Failures](https://sre.google/sre-book/addressing-cascading-failures/)
