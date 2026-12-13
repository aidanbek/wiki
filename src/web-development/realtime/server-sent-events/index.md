# Server-Sent Events (SSE)

SSE — это обычный HTTP-ответ с типом `text/event-stream`, который сервер не закрывает и дописывает по мере появления
событий. Канал односторонний: сервер пишет, клиент читает; всё, что клиент хочет сообщить, он отправляет отдельными
HTTP-запросами. Протокол текстовый, переподключение и возобновление с места обрыва описаны в стандарте и встроены в
браузерный `EventSource`. Типовые применения: стриминг ответа LLM, прогресс долгой операции, уведомления, статусы
заказа. Когда нужен двусторонний обмен с малой задержкой — [WebSockets](../websockets/index.md); сравнение
вариантов — на [странице раздела](../index.md).

Сверено с HTML Living Standard (раздел Server-sent events), документацией Laravel 13.x (HTTP Responses, Octane),
nginx 1.31 (`ngx_http_proxy_module`), Traefik v3.8 и `net/http` Go 1.27 (декабрь 2026). Код на странице не
запускался.

## Формат потока

Ответ сервера:

```http
HTTP/1.1 200 OK
Content-Type: text/event-stream
Cache-Control: no-cache
X-Accel-Buffering: no

retry: 3000

: ping

id: 41
event: order.status
data: {"order_id": 1001, "status": "paid"}

id: 42
data: первая строка
data: вторая строка

```

Событие — это группа строк `поле: значение`, которая заканчивается пустой строкой. Пока пустая строка не пришла,
клиент событие не отдаёт обработчику; событие, оборванное концом потока, отбрасывается.

| Строка | Смысл |
| --- | --- |
| `data:` | Полезная нагрузка. Несколько строк `data:` подряд склеиваются через `\n` |
| `event:` | Тип события. Без него тип — `message`, и событие попадает в `onmessage` |
| `id:` | Идентификатор события; клиент запоминает его как «последний полученный» |
| `retry:` | Пауза перед переподключением в миллисекундах, только цифры |
| `: текст` | Комментарий, клиент его игнорирует. Используется как heartbeat |

Правила разбора, о которые спотыкаются чаще всего:

- Поток всегда в UTF-8, другую кодировку объявить нельзя. Строки заканчиваются `\n`, `\r\n` или `\r`.
- Один пробел после двоеточия отбрасывается: `data:x` и `data: x` равнозначны.
- Имена полей чувствительны к регистру, неизвестные поля игнорируются.
- Перевод строки внутри данных разрывает событие. JSON сериализуют в одну строку, многострочный текст режут на
  несколько `data:`.
- `id:` с символом NULL игнорируется. Событие без `id:` не сбрасывает запомненный идентификатор.
- Событие с `event: order.status` не приходит в `onmessage`, только в `addEventListener('order.status', …)`.

## Переподключение и Last-Event-ID

Клиент переподключается сам, если соединение закрылось или оборвалось. Перед повтором он ждёт время из последнего
`retry:` (без него — значение по умолчанию, которое выбирает браузер) и отправляет запрос с заголовком:

```http
GET /api/orders/1001/events HTTP/1.1
Accept: text/event-stream
Last-Event-ID: 42
```

Заголовок уходит, только если клиент получил хотя бы один `id:`. Дальше работа сервера: отдать события после 42 и
продолжить поток. Для этого события должны где-то лежать с монотонным идентификатором — таблица с автоинкрементом,
Redis Stream (его ID подходит как `id:`), журнал сообщений чата. Если источник — Redis Pub/Sub, пропущенное за время
обрыва восстановить неоткуда (см.
[Pub/Sub и Streams](../../../databases/nosql/key-value/redis/pubsub-and-streams/index.md)); тогда после
переподключения клиент перечитывает состояние обычным запросом.

Когда клиент не переподключается:

| Ответ сервера | Поведение `EventSource` |
| --- | --- |
| `200` и `text/event-stream`, затем обрыв | Переподключение через `retry` |
| `204 No Content` | Переподключения нет — так сервер говорит «поток закончен» |
| Статус не `200` или другой `Content-Type` | Соединение считается проваленным, повторов нет, `readyState = CLOSED` |
| Сетевая ошибка | Повтор, если браузер не счёл его бессмысленным |

Отсюда правило для ошибок: `401` или `500` на запрос потока останавливают `EventSource` навсегда, приложение должно
поймать `onerror`, проверить `readyState` и решить само (обновить сессию, создать новый объект). Конечный поток —
ответ LLM, прогресс импорта — закрывает клиент вызовом `close()` по финальному событию, иначе браузер переподключится
и запрос выполнится заново.

## Клиент: EventSource или fetch

```js
const source = new EventSource('/api/orders/1001/events', { withCredentials: true });

source.addEventListener('order.status', (event) => {
    render(JSON.parse(event.data));
});

source.onerror = () => {
    if (source.readyState === EventSource.CLOSED) {
        scheduleManualReconnect();
    }
};
```

Ограничения `EventSource`: только `GET`, тела запроса нет, свои заголовки задать нельзя. Единственная настройка —
`withCredentials`, она включает отправку cookie на другой origin (нужен CORS с `Access-Control-Allow-Credentials`).

| Задача | Решение |
| --- | --- |
| Аутентификация в браузере на своём домене | Сессионная cookie, `EventSource` отправит её сам |
| `Authorization: Bearer`, `POST` с телом (вопрос к LLM) | `fetch` и чтение `response.body` |
| Токен в query-строке | Только короткоживущий и одноразовый: URL попадает в логи прокси |
| Клиент не браузер (мобильное приложение, другой сервис) | Любой HTTP-клиент с потоковым чтением |

С `fetch` формат потока тот же, но разбор, переподключение и `Last-Event-ID` — на клиенте:

```js
const response = await fetch('/api/chats/77/messages', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Accept: 'text/event-stream' },
    body: JSON.stringify({ text: 'Подбери колодки на Camry 70' }),
    signal: abortController.signal,
});

const reader = response.body.pipeThrough(new TextDecoderStream()).getReader();
let buffer = '';

for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    buffer += value;
    const events = buffer.split('\n\n');
    buffer = events.pop();
    events.forEach(handleRawEvent);
}
```

Чанки сети не совпадают с границами событий, поэтому хвост без пустой строки остаётся в буфере до следующего чтения.
`abortController.abort()` закрывает соединение — это и есть кнопка «Остановить генерацию».

## Число соединений: HTTP/1.1 и HTTP/2

По HTTP/1.1 браузер держит не больше 6 соединений на домен, и лимит общий для всех вкладок. Каждый поток SSE занимает
одно соединение целиком: шесть вкладок с открытым потоком — и седьмая не может загрузить даже обычную страницу с того
же домена. В Chrome и Firefox это поведение закрыто как «Won't fix».

По [HTTP/2](../../http/http-2/index.md) поток SSE — один стрим внутри общего соединения. Число одновременных стримов
стороны согласуют при установке соединения (по MDN, по умолчанию 100). HTTP/2 нужен на участке браузер → первый
прокси; от прокси к приложению соединение может остаться HTTP/1.1. Если HTTP/2 до браузера включить нельзя, выходы
такие: один поток на вкладку с мультиплексированием типов событий через `event:`, один `EventSource` на все вкладки
в `SharedWorker` (вариант из стандарта) или отдельный поддомен под потоки.

## Прокси: буферизация, сжатие, таймауты

Поток ломается на прокси двумя способами: события копятся в буфере и приходят пачкой, либо соединение рвётся по
таймауту простоя.

```nginx
location /api/stream/ {
    proxy_pass http://app;
    proxy_buffering off;
    proxy_cache off;
    proxy_read_timeout 1h;
    gzip off;
}
```

| Узел | Параметр | По умолчанию | Что делать |
| --- | --- | --- | --- |
| nginx | `proxy_buffering` | `on` | `off` в `location` или заголовок ответа `X-Accel-Buffering: no` |
| nginx | `proxy_read_timeout` | `60s` между двумя чтениями от приложения | Heartbeat чаще таймаута или увеличить |
| nginx | `proxy_http_version` | `1.1` с версии 1.29.7, раньше `1.0` | На старых версиях задать `1.1` явно |
| Traefik | `respondingTimeouts.writeTimeout` | `0s` — без предела | Не ограничивать на entryPoint с потоками |
| Traefik | `responseForwarding.flushInterval` | `100ms` | Для потоковых ответов игнорируется, запись уходит сразу |
| WAF, CDN, балансировщик | Таймаут простоя, буферизация | У каждого свой | Узнать значение; heartbeat чаще него |

- `X-Accel-Buffering: no` удобнее директивы: приложение само помечает потоковые ответы, конфиг прокси общий.
  Заголовок перестаёт работать, если в nginx он перечислен в `proxy_ignore_headers`.
- Сжатие копит данные до заполнения своего буфера, поэтому для `text/event-stream` его отключают на каждом узле
  цепочки. Проверка — `curl -N` через внешний адрес: события должны появляться по одному.
- Heartbeat — строка-комментарий `: ping` раз в 15 секунд (интервал из стандарта). Он сбрасывает таймауты простоя на
  всех узлах и заодно позволяет серверу заметить ушедшего клиента: запись в закрытое соединение возвращает ошибку.

## Цена соединения на сервере

| Среда | Что занято, пока поток открыт | Следствие |
| --- | --- | --- |
| PHP-FPM | Воркер целиком | `pm.max_children` потоков — и сайт перестаёт отвечать |
| Laravel Octane | Воркер Octane | То же, но воркеров обычно меньше, чем у FPM |
| Go | Горутина и буферы соединения | Десятки тысяч потоков на процесс; предел — память и дескрипторы |

Под PHP длинные потоки выносят в отдельный пул или отдельный деплоймент, чтобы они не съедали воркеры обычного API, и
ограничивают длительность: поток, которому нечего сказать, закрывают, клиент переподключится. У Octane предел времени
запроса `max_execution_time` в `config/octane.php` равен 30 секундам; для потоков его поднимают или ставят `0`, после
изменения сервер перезапускают. Состояние между запросами и остальное про Octane — на
[странице Octane](../../../languages/php/laravel/octane/index.md).

## Laravel

`response()->eventStream()` принимает замыкание-генератор, ставит тип `text/event-stream` и превращает каждый `yield`
в событие. По документации событие по умолчанию называется `update`, а после конца генератора Laravel сам отправляет
`</stream>`; финальное событие меняют аргументом `endStreamWith`.

```php
use Illuminate\Http\StreamedEvent;
use Illuminate\Support\Facades\Route;

Route::get('/chats/{chat}/stream', function (Chat $chat, Assistant $assistant) {
    return response()->eventStream(function () use ($chat, $assistant) {
        foreach ($assistant->streamReply($chat) as $delta) {
            yield new StreamedEvent(event: 'delta', data: json_encode(['text' => $delta]));
        }
    }, endStreamWith: new StreamedEvent(event: 'done', data: '{}'));
});
```

`Chat` и `Assistant` — классы приложения. У `StreamedEvent` в документации только `event` и `data`. Когда нужны `id:`,
`retry:` и heartbeat, поток пишут вручную через `response()->stream()`:

```php
Route::get('/orders/{order}/events', function (Request $request, Order $order, OrderEventLog $log) {
    $cursor = (int) $request->header('Last-Event-ID', '0');

    return response()->stream(function () use ($order, $log, $cursor): void {
        echo "retry: 3000\n\n";
        $deadline = time() + 300;
        $lastWrite = time();

        while (time() < $deadline && ! connection_aborted()) {
            foreach ($log->after($order->id, $cursor) as $event) {
                echo "id: {$event->id}\nevent: {$event->type}\ndata: ".json_encode($event->payload)."\n\n";
                $cursor = $event->id;
                $lastWrite = time();
            }

            if (time() - $lastWrite >= 15) {
                echo ": ping\n\n";
                $lastWrite = time();
            }

            if (ob_get_level() > 0) {
                ob_flush();
            }
            flush();
            sleep(1);
        }
    }, 200, [
        'Content-Type' => 'text/event-stream',
        'Cache-Control' => 'no-cache',
        'X-Accel-Buffering' => 'no',
    ]);
});
```

`OrderEventLog::after()` — выборка событий заказа с `id` больше курсора. Поток живёт не дольше пяти минут: воркер
освобождается, клиент переподключается с `Last-Event-ID`. Если замыкание `stream()` возвращает генератор, Laravel сам
сбрасывает буфер между значениями и отключает буферизацию nginx — `ob_flush()` и `flush()` тогда не нужны.

## Go

```go
func (s *Server) orderEvents(w http.ResponseWriter, r *http.Request) {
	rc := http.NewResponseController(w)
	header := w.Header()
	header.Set("Content-Type", "text/event-stream")
	header.Set("Cache-Control", "no-cache")
	header.Set("X-Accel-Buffering", "no")

	events := s.broker.Subscribe(r.Context(), r.PathValue("order"), r.Header.Get("Last-Event-ID"))
	heartbeat := time.NewTicker(15 * time.Second)
	defer heartbeat.Stop()

	fmt.Fprint(w, "retry: 3000\n\n")
	_ = rc.Flush()

	for {
		var frame string
		select {
		case <-r.Context().Done():
			return
		case <-s.draining:
			return
		case <-heartbeat.C:
			frame = ": ping\n\n"
		case event, ok := <-events:
			if !ok {
				return
			}
			frame = fmt.Sprintf("id: %s\nevent: %s\ndata: %s\n\n", event.ID, event.Type, event.JSON)
		}

		_ = rc.SetWriteDeadline(time.Now().Add(10 * time.Second))
		if _, err := io.WriteString(w, frame); err != nil {
			return
		}
		if err := rc.Flush(); err != nil {
			return
		}
	}
}
```

- `s.broker` и `s.draining` — части приложения: подписка на события и канал, закрываемый при остановке.
  `r.Context()` отменяется, когда клиент закрыл соединение; по нему же отменяют запрос к LLM и подписку.
- `Server.WriteTimeout` действует на весь ответ и обрывает длинный поток. Его либо не ставят на сервере с потоками,
  либо, как здесь, передвигают дедлайн перед каждой записью через `ResponseController.SetWriteDeadline`.
- Дедлайн записи заодно защищает от клиента, который перестал читать: запись не блокируется бесконечно.

## Стриминг ответа LLM

Типовой сценарий ИИ-чата: клиент отправляет вопрос, сервис чата вызывает агента или модель и пересылает токены по мере
генерации.

- **Формат.** Свои типы событий: `delta` с куском текста, `tool` для промежуточных шагов, `done` с итогом
  (идентификатор сообщения, расход токенов), `error` с кодом. Ошибку после начала потока статусом HTTP уже не
  передать: `200` отправлен с первым байтом.
- **Сохранение.** Ответ накапливают на сервере и пишут в историю по завершении, а не полагаются на клиента:
  соединение может оборваться на середине.
- **Обрыв клиента.** Варианты — отменить запрос к модели (экономия токенов) или дать ему закончиться и сохранить
  ответ, чтобы клиент забрал его после перезагрузки. Выбор делают явно; по умолчанию PHP продолжает или прерывает
  скрипт в зависимости от `ignore_user_abort`.
- **Возобновление.** Если ответ нельзя терять при обрыве, генерацию отвязывают от HTTP-запроса: задача в очереди
  пишет токены в Redis Stream, эндпоинт потока читает стрим с позиции `Last-Event-ID`. Запрос `POST` тогда только
  создаёт сообщение, а поток открывается отдельным `GET`.
- **Долгое молчание.** Модель может думать дольше таймаута простоя прокси. Heartbeat идёт с первого байта, а не с
  первого токена.
- **Лимиты.** Один поток — один занятый воркер и одно соединение к провайдеру модели. Ограничивают число одновременных
  генераций на пользователя и общее.

## Завершение при выкладке

При остановке пода открытые потоки не должны ни висеть до `SIGKILL`, ни обрываться молча на середине ответа.

1. После `SIGTERM` процесс перестаёт принимать новые соединения и снимается с балансировки.
2. Бесконечные потоки (уведомления, статусы) закрываются сразу: клиент переподключится через `retry:` и попадёт на
   новый под. Конечные потоки (ответ LLM) дорабатывают в пределах `terminationGracePeriodSeconds`.
3. Клиент возобновляет поток по `Last-Event-ID`; без идентификаторов он перечитывает состояние.

В Go `Server.Shutdown` ждёт завершения активных обработчиков, а поток сам не закончится; поэтому обработчик слушает
канал остановки (`s.draining` в примере), который закрывают перед вызовом `Shutdown`. У Octane воркеры перезапускает
`octane:reload`; как он обходится с незавершённым потоком на конкретном сервере (FrankenPHP, Swoole, RoadRunner),
проверяют на стенде. Все клиенты переподключаются одновременно, через одинаковый `retry:` — новым подам нужен запас по
соединениям; сигналы и порядок остановки пода описаны в
[Pod lifecycle](../../../infrastructure/containerization/k8s/pod-lifecycle/index.md).

## Типичные ошибки

- События приходят пачкой раз в минуту: буферизация или сжатие на одном из прокси.
- Поток рвётся ровно через 60 секунд тишины: `proxy_read_timeout` по умолчанию, heartbeat нет.
- После `401` поток не восстанавливается: `EventSource` не повторяет запрос при статусе, отличном от `200`.
- Ответ LLM генерируется дважды: конечный поток закрылся, `EventSource` переподключился, запрос выполнился снова.
- Закончились воркеры FPM или Octane: потоки живут в общем пуле с обычным API.

## См. также

- [Realtime](../index.md) — выбор между опросом, SSE и WebSocket.
- [WebSockets](../websockets/index.md), [Long Polling](../long-polling/index.md).
- [HTTP/2](../../http/http-2/index.md) — мультиплексирование стримов.
- [Laravel Octane](../../../languages/php/laravel/octane/index.md),
  [Traefik](../../../infrastructure/web-servers/traefik/index.md),
  [Nginx](../../../infrastructure/web-servers/nginx/index.md).
- [Pub/Sub и Streams в Redis](../../../databases/nosql/key-value/redis/pubsub-and-streams/index.md) — источник
  событий и журнал для возобновления.

## Источники

- [HTML Living Standard: Server-sent events](https://html.spec.whatwg.org/multipage/server-sent-events.html)
- [MDN: Using server-sent events](https://developer.mozilla.org/en-US/docs/Web/API/Server-sent_events/Using_server-sent_events)
- [Laravel 13.x: HTTP Responses — Streamed Responses, Event Streams](https://laravel.com/docs/13.x/responses#streamed-responses)
- [Laravel 13.x: Octane](https://laravel.com/docs/13.x/octane)
- [nginx: ngx_http_proxy_module](https://nginx.org/en/docs/http/ngx_http_proxy_module.html) — `proxy_buffering`,
  `proxy_read_timeout`, `proxy_http_version`
- [Traefik v3.8: EntryPoints](https://doc.traefik.io/traefik/reference/install-configuration/entrypoints/) —
  `respondingTimeouts`
- [Traefik v3.8: HTTP Services](https://doc.traefik.io/traefik/reference/routing-configuration/http/load-balancing/service/)
  — `flushInterval`
- [Go: net/http](https://pkg.go.dev/net/http) — `ResponseController`, `Server.WriteTimeout`
