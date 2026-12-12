# Concurrency в Go

Горутины, каналы, `sync`, `context` и `errgroup` — и набор приёмов, которыми из них собирают рабочий код. Общая теория
(что такое race condition, deadlock, зачем mutex) — в разделе [Concurrency](../../../fundamentals/concurrency/index.md);
здесь только то, как это устроено и чем оборачивается в Go. Версия — Go 1.27, отличия по версиям указаны явно.

## Горутины

`go f()` запускает функцию в новой горутине и сразу возвращает управление. Три свойства, из которых следует всё
остальное:

- У горутины нет идентификатора и нет handle: её нельзя ни дождаться, ни убить снаружи. Ожидание и остановку
  проектирует тот, кто её запустил, — через `WaitGroup`, канал или `context`.
- Когда `main` возвращается, процесс завершается, не дожидаясь остальных горутин.
- Паника в любой горутине, которую никто не перехватил через `recover`, роняет весь процесс (см.
  [Errors](../errors/index.md)).

Правило, которое снимает большинство проблем: запускаешь горутину — в этот же момент знай, когда и как она
завершится. Если ответа нет, это будущая утечка.

С Go 1.22 переменная цикла `for` создаётся заново на каждой итерации (для модулей с `go 1.22` и выше в `go.mod`),
поэтому замыкание `go func() { use(i) }()` внутри цикла безопасно. В коде под более старую версию языка оно захватывает
одну общую переменную — это классическая гонка.

## Каналы

Канал — типизированная очередь с синхронизацией. Небуферизованный (`make(chan T)`) — это рандеву: отправка
блокируется, пока получатель не заберёт значение. Буферизованный (`make(chan T, n)`) блокирует отправителя только при
заполненном буфере. Буфер — не способ «починить» дедлок: он лишь откладывает момент блокировки до `n`-го элемента.

Поведение операций зависит от состояния канала — эту таблицу стоит знать наизусть:

| Операция | `nil`-канал | открытый | закрытый |
|----------|-------------|----------|----------|
| `ch <- v` | блокируется навсегда | блокируется до получателя или места в буфере | panic |
| `<-ch` | блокируется навсегда | блокируется до значения | остаток буфера, затем сразу zero value и `ok == false` |
| `close(ch)` | panic | закрывает | panic |

Отсюда правила:

- Закрывает канал отправитель, и только один раз. Получатель не закрывает никогда: отправка в закрытый канал —
  panic. Если отправителей несколько, канал закрывает отдельная горутина после `wg.Wait()`.
- Закрытие — это широковещательный сигнал «значений больше не будет»: его получают все читатели сразу. Закрывать
  канал, чтобы «освободить ресурс», не нужно — канал собирает GC.
- Направление в сигнатуре (`<-chan T` — только чтение, `chan<- T` — только запись) проверяет компилятор; функция,
  вернувшая `<-chan T`, остаётся единственным владельцем канала.

```go
package main

import (
	"fmt"
	"time"
)

func produce(n int) <-chan int {
	out := make(chan int)
	go func() {
		defer close(out)
		for i := range n {
			out <- i
		}
	}()
	return out
}

func main() {
	for v := range produce(3) {
		fmt.Println(v)
	}

	results := make(chan string, 1)
	go func() {
		time.Sleep(50 * time.Millisecond)
		results <- "done"
	}()

	select {
	case r := <-results:
		fmt.Println(r)
	case <-time.After(10 * time.Millisecond):
		fmt.Println("timeout")
	}
}
```

Программа печатает `0 1 2` и `timeout`. `for range` по каналу завершается, когда канал закрыт и вычитан. Буфер в один
элемент у `results` здесь обязателен: после таймаута читателя уже нет, и с небуферизованным каналом горутина
навсегда зависла бы на отправке.

### select

`select` ждёт первую готовую операцию из нескольких. Если готовы несколько — выбирает случайную, порядок `case` не
задаёт приоритет. `default` делает `select` неблокирующим. `case` с `nil`-каналом не срабатывает никогда — так ветку
выключают на лету, присвоив переменной канала `nil`. Пустой `select {}` блокирует горутину навсегда.

## sync

- `sync.Mutex` — выбор по умолчанию для защиты общего состояния. Мьютекс не реентерабельный: повторный `Lock` в той
  же горутине — дедлок. `defer mu.Unlock()` сразу после `Lock`.
- `sync.RWMutex` пускает много читателей одновременно, но сложнее внутри; брать его стоит после замера, при заметном
  перевесе чтений (подробнее — [reader-writer](../../../fundamentals/concurrency/patterns/reader-writer/index.md)).
- `sync.WaitGroup` — дождаться группы горутин. С Go 1.25 есть метод `wg.Go(f)`, который сам делает `Add(1)` и
  `Done()`; он убирает типовую ошибку «`Add` вызван внутри горутины» (её же с 1.25 ловит анализатор `waitgroup` в
  `go vet`).
- `sync.Once`, а с Go 1.21 — `sync.OnceFunc`, `OnceValue`, `OnceValues`: ленивая инициализация ровно один раз.
- `sync/atomic` с типами `atomic.Int64`, `atomic.Bool`, `atomic.Pointer[T]` — для одиночных счётчиков и флагов.

Значения типов из `sync` нельзя копировать после первого использования: структуру с мьютексом передают по указателю.
Копирование ловит `go vet` (анализатор `copylocks`).

```go
package main

import (
	"fmt"
	"sync"
	"sync/atomic"
)

type Counter struct {
	mu sync.Mutex
	m  map[string]int
}

func (c *Counter) Inc(key string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.m[key]++
}

func (c *Counter) Get(key string) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.m[key]
}

var loadConfig = sync.OnceValue(func() map[string]string {
	fmt.Println("config loaded")
	return map[string]string{"env": "dev"}
})

func main() {
	c := &Counter{m: map[string]int{}}
	var hits atomic.Int64
	var wg sync.WaitGroup
	for range 100 {
		wg.Go(func() {
			c.Inc("a")
			hits.Add(1)
			_ = loadConfig()
		})
	}
	wg.Wait()
	fmt.Println(c.Get("a"), hits.Load(), loadConfig()["env"])
}
```

Вывод: `config loaded` один раз, затем `100 100 dev`.

Когда канал, а когда мьютекс: канал — если данные передаются от одной горутины другой или нужно сообщить о событии;
мьютекс — если несколько горутин читают и меняют одно состояние (кэш, счётчик, map). Выражать защиту состояния через
каналы обычно длиннее и медленнее.

## context

`context.Context` несёт по цепочке вызовов сигнал отмены, дедлайн и request-scoped значения. Правила из документации
пакета:

- `ctx` — первый параметр функции; в структурах контекст не хранят.
- `nil` не передают; когда контекста ещё нет — `context.TODO()`.
- `cancel` вызывают всегда, обычно `defer cancel()` сразу после создания: иначе дочерний контекст и его таймер живут,
  пока не отменится родитель. Забытый `cancel` находит `go vet` (`lostcancel`).
- `WithValue` — только для данных запроса, пересекающих границы API (trace id, аутентифицированный пользователь), не
  для опциональных параметров функций.

Отмена кооперативная: контекст ничего не прерывает сам. Функция должна либо передать `ctx` дальше (в
`http.NewRequestWithContext`, `db.QueryContext`), либо сама слушать `ctx.Done()` в `select`.

```go
package main

import (
	"context"
	"errors"
	"fmt"
	"time"
)

func slowQuery(ctx context.Context, d time.Duration) (string, error) {
	select {
	case <-time.After(d):
		return "rows", nil
	case <-ctx.Done():
		return "", ctx.Err()
	}
}

func main() {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()

	_, err := slowQuery(ctx, time.Second)
	fmt.Println(err, errors.Is(err, context.DeadlineExceeded))

	ctx2, cancel2 := context.WithCancelCause(context.Background())
	cancel2(errors.New("client went away"))
	_, err = slowQuery(ctx2, time.Second)
	fmt.Println(err, "/", context.Cause(ctx2))
}
```

Вывод: `context deadline exceeded true` и `context canceled / client went away`.

Полезные функции помимо `WithCancel`/`WithTimeout`/`WithDeadline`: `WithCancelCause` и `Cause` (Go 1.20) — причина
отмены вместо безликого `context canceled`; `WithoutCancel` (1.21) — контекст с теми же значениями, но без отмены
родителя, для работы, которая должна пережить запрос (запись аудита); `AfterFunc` (1.21) — выполнить функцию при
отмене.

Дедлайн наследуется и только сужается: дочерний контекст не может жить дольше родительского. В HTTP-сервере
`r.Context()` отменяется, когда клиент закрыл соединение, — запрос в БД с этим контекстом прервётся сам.

## Паттерны

### Worker pool

Фиксированное число горутин читает задачи из одного канала. Закрытие `jobs` завершает воркеров, а `results` закрывает
отдельная горутина после того, как все воркеры вышли.

```go
package main

import (
	"fmt"
	"sync"
)

func worker(jobs <-chan int, results chan<- int) {
	for j := range jobs {
		results <- j * j
	}
}

func main() {
	jobs := make(chan int)
	results := make(chan int)

	var wg sync.WaitGroup
	for range 3 {
		wg.Go(func() { worker(jobs, results) })
	}
	go func() {
		wg.Wait()
		close(results)
	}()
	go func() {
		defer close(jobs)
		for i := 1; i <= 9; i++ {
			jobs <- i
		}
	}()

	sum := 0
	for r := range results {
		sum += r
	}
	fmt.Println(sum)
}
```

Вывод: `285`. В отличие от пула потоков в других языках, горутины дёшевы, и пул в Go нужен не для экономии на
создании, а для ограничения параллелизма: чтобы не открыть 10 000 соединений к базе разом.

### errgroup: группа с ошибкой, отменой и лимитом

`golang.org/x/sync/errgroup` закрывает самый частый случай — «запусти N задач, дождись всех, верни первую ошибку,
остальные отмени». `WithContext` возвращает контекст, который отменяется при первой ненулевой ошибке или при возврате
из `Wait`. `SetLimit(n)` ограничивает число одновременно работающих горутин: `g.Go` блокируется, пока нет свободного
слота. Проверено на `golang.org/x/sync` v0.25.0.

```go
package main

import (
	"context"
	"errors"
	"fmt"
	"time"

	"golang.org/x/sync/errgroup"
)

func fetch(ctx context.Context, id int) (string, error) {
	if id == 3 {
		return "", fmt.Errorf("fetch %d: %w", id, errors.New("upstream 503"))
	}
	select {
	case <-time.After(50 * time.Millisecond):
		return fmt.Sprintf("item-%d", id), nil
	case <-ctx.Done():
		return "", ctx.Err()
	}
}

func main() {
	ids := []int{1, 2, 3, 4, 5, 6}
	out := make([]string, len(ids))

	g, ctx := errgroup.WithContext(context.Background())
	g.SetLimit(2)
	for i, id := range ids {
		g.Go(func() error {
			v, err := fetch(ctx, id)
			if err != nil {
				return err
			}
			out[i] = v
			return nil
		})
	}
	if err := g.Wait(); err != nil {
		fmt.Println("failed:", err)
		return
	}
	fmt.Println(out)
}
```

Вывод: `failed: fetch 3: upstream 503`. Задачи 4–6 получают уже отменённый контекст и выходят сразу. Каждая горутина
пишет в свой элемент `out[i]` — это не гонка, мьютекс не нужен. Писать из горутин в общий `map` или делать `append` в
общий slice без мьютекса нельзя.

### Pipeline, fan-out и fan-in

Pipeline — цепочка стадий, соединённых каналами; каждая стадия владеет своим выходным каналом и закрывает его.
Fan-out — несколько горутин читают один канал; fan-in (`merge`) — сводит несколько каналов в один. Главное правило:
каждая отправка стоит в `select` рядом с `ctx.Done()`, иначе при раннем выходе потребителя стадии зависнут на отправке.

```go
package main

import (
	"context"
	"fmt"
	"sync"
)

func generate(ctx context.Context, nums ...int) <-chan int {
	out := make(chan int)
	go func() {
		defer close(out)
		for _, n := range nums {
			select {
			case out <- n:
			case <-ctx.Done():
				return
			}
		}
	}()
	return out
}

func square(ctx context.Context, in <-chan int) <-chan int {
	out := make(chan int)
	go func() {
		defer close(out)
		for n := range in {
			select {
			case out <- n * n:
			case <-ctx.Done():
				return
			}
		}
	}()
	return out
}

func merge(ctx context.Context, ins ...<-chan int) <-chan int {
	out := make(chan int)
	var wg sync.WaitGroup
	for _, in := range ins {
		wg.Go(func() {
			for v := range in {
				select {
				case out <- v:
				case <-ctx.Done():
					return
				}
			}
		})
	}
	go func() {
		wg.Wait()
		close(out)
	}()
	return out
}

func main() {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	src := generate(ctx, 1, 2, 3, 4, 5, 6)
	workers := []<-chan int{square(ctx, src), square(ctx, src), square(ctx, src)}

	for v := range merge(ctx, workers...) {
		if v > 20 {
			fmt.Println("stop at", v)
			break
		}
		fmt.Println(v)
	}
}
```

Порядок результатов после fan-out не гарантирован. Потребитель выходит по `break`, `defer cancel()` отменяет контекст,
и все стадии завершаются — без `ctx` они остались бы висеть.

### Семафор на буферизованном канале

Канал ёмкостью `n` работает как счётный семафор: отправка занимает слот, чтение освобождает.

```go
package main

import (
	"fmt"
	"sync"
	"time"
)

func main() {
	sem := make(chan struct{}, 3)
	var wg sync.WaitGroup
	start := time.Now()

	for range 9 {
		sem <- struct{}{}
		wg.Go(func() {
			defer func() { <-sem }()
			time.Sleep(20 * time.Millisecond)
		})
	}
	wg.Wait()
	fmt.Println(time.Since(start).Round(20 * time.Millisecond))
}
```

Вывод: `60ms` — девять задач по 20 мс идут тройками. Слот занимается до `go`, поэтому цикл не плодит горутины быстрее,
чем они выполняются (backpressure). Если захватывать слот внутри горутины, параллелизм работы ограничен, но число
ожидающих горутин — нет. Для того же эффекта без ручного канала — `errgroup.SetLimit`.

## Утечки горутин

Горутина утекла, если она заблокирована навсегда: память её стека и всё, на что он ссылается, не освобождается.
Типовые причины:

- отправка в канал, который больше никто не читает (читатель вышел по таймауту или ошибке);
- чтение из канала, который никогда не закроют;
- забытый `cancel` или работа без дедлайна на сетевом вызове;
- `mu.Lock()` без `Unlock` на одном из путей возврата.

Пример первой причины: опрашиваем три реплики и берём первый ответ, две оставшиеся горутины зависают на отправке.

```go
package main

import (
	"fmt"
	"os"
	"runtime"
	"runtime/pprof"
	"time"
)

func firstResult(replicas int) string {
	ch := make(chan string)
	for i := range replicas {
		go func() {
			time.Sleep(time.Duration(i+1) * 10 * time.Millisecond)
			ch <- fmt.Sprintf("replica-%d", i)
		}()
	}
	return <-ch
}

func main() {
	fmt.Println(firstResult(3))
	time.Sleep(100 * time.Millisecond)
	fmt.Println("goroutines:", runtime.NumGoroutine())
	pprof.Lookup("goroutineleak").WriteTo(os.Stdout, 1)
}
```

Вывод на Go 1.27.1 (пути сокращены):

```text
replica-0
goroutines: 3
goroutineleak profile: total 2
2 @ 0x47d82a 0x41421c 0x413e17 0x4dec6c 0x483561
#	0x4dec6b	main.firstResult.func1+0x8b	/tmp/leak/main.go:16
```

Исправление — `make(chan string, replicas)`: каждой горутине хватит места в буфере, и она завершится. Если реплик
много, а работа дорогая, остальным передают `ctx` и отменяют его после первого ответа.

Как находить:

- Метрика числа горутин (`runtime.NumGoroutine()`, в Prometheus-клиенте — `go_goroutines`). Монотонный рост под
  ровной нагрузкой — утечка.
- Профиль `goroutine`: `curl 'http://localhost:6060/debug/pprof/goroutine?debug=1'` группирует горутины по
  одинаковому стеку с числом в начале строки; тысячи горутин на одной строке `chan send` — место утечки. `debug=2`
  печатает каждую горутину отдельно с временем ожидания (`chan receive, 15 minutes`).
- Профиль `goroutineleak` — экспериментальный в Go 1.26 (`GOEXPERIMENT=goroutineleakprofile`), включён по умолчанию с
  Go 1.27, эндпоинт `/debug/pprof/goroutineleak`. Он показывает только горутины, которые заблокированы на примитиве,
  недостижимом из работающих горутин, то есть не могут быть разбужены. Ограничение из release notes: утечку не видно,
  если канал или мьютекс достижим через глобальную переменную или локальную переменную работающей горутины.

Как снимать профили — в [Testing and Profiling](../testing-and-profiling/index.md).

## Data race и `-race`

Data race — одновременный доступ к одной переменной из двух горутин, где хотя бы один доступ — запись, без
синхронизации. Результат не определён: потерянные обновления, порванные значения, а для `map` — немедленное
`fatal error: concurrent map writes`, которое не перехватывается `recover`.

```go
package main

import (
	"fmt"
	"sync"
)

func main() {
	var wg sync.WaitGroup
	total := 0
	for i := range 1000 {
		wg.Go(func() { total += i })
	}
	wg.Wait()
	fmt.Println(total)
}
```

Без `-race` программа молча печатает разные числа от запуска к запуску вместо 499500. `go run -race .` печатает
отчёт (сокращён) и завершает процесс с кодом 66:

```text
==================
WARNING: DATA RACE
Read at 0x00c000018178 by goroutine 12:
  main.main.func1()
      /tmp/race/main.go:12 +0x33

Previous write at 0x00c000018178 by goroutine 8:
  main.main.func1()
      /tmp/race/main.go:12 +0x4a

Goroutine 12 (running) created at:
  sync.(*WaitGroup).Go()
      /usr/lib/go/src/sync/waitgroup.go:238 +0x72
==================
Found 2 data race(s)
exit status 66
```

Отчёт читают так: два стека — текущий доступ и предыдущий конфликтующий, ниже — где созданы обе горутины. Чинят
мьютексом, `atomic.Int64` или передачей результатов через канал.

Что важно знать о детекторе:

- Включается флагом `-race` у `go test`, `go run`, `go build`, `go install`. Требует cgo (`CGO_ENABLED=1`) и, кроме
  macOS, установленного компилятора C.
- Находит только гонки, которые реально случились в этом запуске: путь кода, который не выполнялся, не проверен.
  Поэтому `go test -race ./...` в CI обязателен, но не достаточен — гонки под нагрузкой ловят, запуская собранный с
  `-race` бинарь на стенде.
- Цена по документации: память в 5–10 раз больше, время выполнения в 2–20 раз. В production такой бинарь обычно не
  держат постоянно.
- `GORACE="halt_on_error=1"` останавливает на первой гонке; `log_path=/path/prefix` пишет отчёты в файлы.

Отсутствие data race не означает отсутствие race condition: «проверил под мьютексом, отпустил, потом записал под
мьютексом» синхронизировано корректно, но логически неверно — см.
[race conditions](../../../fundamentals/concurrency/concepts/race-conditions/index.md).

## См. также

- [Scheduler and Memory](../scheduler-and-memory/index.md) — как рантайм исполняет горутины.
- [Errors](../errors/index.md) — ошибки и паники в горутинах.
- [Deadlocks](../../../fundamentals/concurrency/concepts/deadlocks/index.md),
  [Thread Pool](../../../fundamentals/concurrency/patterns/thread-pool/index.md),
  [Semaphore](../../../fundamentals/concurrency/synchronization/semaphore/index.md) — те же идеи вне Go.

## Источники

- [Package context](https://pkg.go.dev/context) — правила использования и список функций.
- [Go Concurrency Patterns: Pipelines and cancellation](https://go.dev/blog/pipelines) — правила построения pipeline.
- [Package errgroup](https://pkg.go.dev/golang.org/x/sync/errgroup) — семантика `WithContext`, `SetLimit`, `Wait`.
- [Data Race Detector](https://go.dev/doc/articles/race_detector) — платформы, накладные расходы, `GORACE`.
- [Go 1.25 Release Notes](https://go.dev/doc/go1.25) — `WaitGroup.Go`, анализатор `waitgroup`.
- [Go 1.26 Release Notes](https://go.dev/doc/go1.26) и [Go 1.27 Release Notes](https://go.dev/doc/go1.27) — профиль
  `goroutineleak`.
- [Go 1.22 Release Notes](https://go.dev/doc/go1.22) — переменная цикла на каждую итерацию.
