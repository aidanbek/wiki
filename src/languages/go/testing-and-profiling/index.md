# Testing and Profiling

Тесты, фаззинг, бенчмарки и профилирование в Go — часть стандартного тулчейна: `go test` и `go tool pprof`, без
PHPUnit, Xdebug и отдельного раннера. Общие принципы — в [Unit Testing](../../../testing/unit-testing/index.md) и
[Profiling](../../../fundamentals/performance/profiling/index.md); здесь — механика Go. Весь вывод на странице снят на
Go 1.27.1.

## Пакет testing

Тест — функция `TestXxx(t *testing.T)` в файле `*_test.go` рядом с кодом. Библиотеки assert-ов в стандартной поставке
нет: сравнивают обычным `if` и сообщают через `t.Errorf` (тест продолжается) или `t.Fatalf` (тест прерывается).

Один файл ниже содержит функцию, table-driven тест, fuzz-тест и бенчмарк — на нём построены примеры до конца раздела.

```go
package slug

import (
	"strings"
	"testing"
)

func Slugify(s string) string {
	fields := strings.FieldsFunc(strings.ToLower(s), func(r rune) bool {
		return !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9')
	})
	return strings.Join(fields, "-")
}

func TestSlugify(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name string
		in   string
		want string
	}{
		{"simple", "Hello World", "hello-world"},
		{"punctuation", "Go: 1.27!", "go-1-27"},
		{"empty", "", ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			if got := Slugify(tt.in); got != tt.want {
				t.Errorf("Slugify(%q) = %q, want %q", tt.in, got, tt.want)
			}
		})
	}
}

func FuzzSlugify(f *testing.F) {
	f.Add("Hello World")
	f.Add("  ")
	f.Fuzz(func(t *testing.T, s string) {
		got := Slugify(s)
		if strings.HasPrefix(got, "-") || strings.HasSuffix(got, "-") || strings.Contains(got, "--") {
			t.Errorf("Slugify(%q) = %q", s, got)
		}
		if Slugify(got) != got {
			t.Errorf("not idempotent: %q", got)
		}
	})
}

func BenchmarkSlugify(b *testing.B) {
	in := strings.Repeat("Hello, World! ", 16)
	b.ReportAllocs()
	for b.Loop() {
		Slugify(in)
	}
}
```

### Table-driven тесты и subtests

Случаи — slice структур, цикл вызывает `t.Run(name, ...)`. Каждый случай становится subtest с собственным именем,
его можно запустить отдельно: аргумент `-run` — регулярные выражения по уровням через `/`.

```bash
go test ./...
go test -run 'TestSlugify/punct' -v .
go test -race -count=1 ./...
```

```text
=== RUN   TestSlugify/punctuation
=== PAUSE TestSlugify/punctuation
=== CONT  TestSlugify/punctuation
--- PASS: TestSlugify (0.00s)
    --- PASS: TestSlugify/punctuation (0.00s)
PASS
```

`go test` кэширует успешные результаты пакета, пока не изменились файлы и флаги; `-count=1` — идиоматичный способ
запустить без кэша.

### t.Parallel

`t.Parallel()` приостанавливает тест (строка `PAUSE` в выводе) и продолжает его параллельно с другими параллельными
тестами, когда последовательная часть закончилась. Параллельные subtests продолжаются после того, как отработало тело
родительского теста, а сам родитель считается завершённым (и его `Cleanup` выполняется) только после них.
Число одновременно идущих тестов ограничено флагом `-parallel` (по умолчанию `GOMAXPROCS`). Пакеты `go test ./...` и
так тестирует параллельно — флаг `-p`.

Ограничения: `t.Setenv` и `t.Chdir` в параллельном тесте вызывают panic (они меняют состояние процесса), а общие
ресурсы — база, порт, каталог — нужно разводить самому. До Go 1.22 в table-driven тесте с `t.Parallel()` требовалась
строка `tt := tt`; с per-iteration переменной цикла она не нужна.

### t.Cleanup, t.TempDir, t.Context и testdata

- `t.Cleanup(f)` — отложенная очистка, привязанная к тесту, а не к функции: её можно зарегистрировать из хелпера,
  выполняется в порядке LIFO после теста и его subtests.
- `t.TempDir()` — уникальный каталог, который удалится сам.
- `t.Context()` (Go 1.24) — контекст, отменяемый перед выполнением cleanup-функций: им останавливают горутины теста.
- `t.Helper()` в функции-хелпере — чтобы в сообщении об ошибке стояла строка вызывающего теста.
- Каталог `testdata` команда `go` игнорирует при сборке; тест запускается с рабочим каталогом пакета, поэтому путь
  `testdata/...` относительный.

Golden-файл — эталонный вывод в `testdata`, который обновляют флагом:

```go
package report

import (
	"flag"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

var update = flag.Bool("update", false, "rewrite golden files")

func render(items []string) string {
	return "Items:\n- " + strings.Join(items, "\n- ") + "\n"
}

func assertGolden(t *testing.T, name, got string) {
	t.Helper()
	path := filepath.Join("testdata", name+".golden")
	if *update {
		if err := os.MkdirAll("testdata", 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(got), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	want, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if got != string(want) {
		t.Errorf("mismatch with %s:\n got: %q\nwant: %q", path, got, want)
	}
}

func TestRender(t *testing.T) {
	assertGolden(t, "render", render([]string{"bolt", "nut"}))
}

func TestWritesToTempDir(t *testing.T) {
	path := filepath.Join(t.TempDir(), "out.txt")
	f, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { f.Close() })

	if _, err := f.WriteString(render(nil)); err != nil {
		t.Fatal(err)
	}
}
```

Первый запуск — `go test -update .`, он создаёт `testdata/render.golden`; дальше обычный `go test .` сравнивает с
эталоном. Дифф golden-файла в merge request показывает, что именно изменилось в выводе.

### Fuzzing

Fuzz-тест (Go 1.18) — `FuzzXxx(f *testing.F)`: `f.Add` задаёт seed corpus, `f.Fuzz` получает функцию, которую движок
вызывает с мутированными входами. Аргументы — только `string`, `[]byte`, числа и `bool`. Проверяют не конкретный
ответ, а свойство: «не паникует», «результат идемпотентен», «decode(encode(x)) == x».

```bash
go test -run '^$' -fuzz=FuzzSlugify -fuzztime=5s .
```

```text
fuzz: elapsed: 0s, gathering baseline coverage: 2/2 completed, now fuzzing with 12 workers
fuzz: elapsed: 3s, execs: 261942 (87295/sec), new interesting: 72 (total: 74)
fuzz: elapsed: 6s, execs: 566155 (101423/sec), new interesting: 81 (total: 83)
PASS
```

`new interesting` — входы, давшие новое покрытие кода. Без `-fuzztime` фаззинг идёт, пока не найдёт падение или его не
остановят. За один запуск фаззится одна функция одного пакета. Найденный падающий вход сохраняется в
`testdata/fuzz/FuzzSlugify/<hash>` и с этого момента выполняется обычным `go test` как регрессионный случай — файл
коммитят вместе с исправлением. Без флага `-fuzz` fuzz-функция просто прогоняет seed corpus. Общая теория — в
[Fuzzing](../../../testing/fuzzing/index.md).

### Бенчмарки

Актуальная форма цикла — `for b.Loop() { ... }` (Go 1.24); документация пакета прямо рекомендует её для новых
бенчмарков вместо `for i := 0; i < b.N; i++` (или `for range b.N`). Отличия:

- подготовка до цикла и очистка после него в измерение не попадают — `b.ResetTimer()` не нужен;
- функция бенчмарка выполняется один раз на замер, а не перезапускается с растущим `b.N`, поэтому дорогая подготовка
  не повторяется;
- аргументы и результаты вызовов в теле цикла компилятор не выбрасывает как мёртвый код — больше не нужен приём с
  глобальной переменной-приёмником. С Go 1.26 `b.Loop` также не мешает inlining в теле цикла.

В одном бенчмарке используют либо `b.Loop`, либо цикл до `b.N`, но не оба сразу.

```bash
go test -run '^$' -bench=. -benchmem -count=10 . | tee new.txt
```

```text
goos: linux
goarch: amd64
cpu: AMD Ryzen AI 5 340 w/ Radeon 840M
BenchmarkSlugify-12    	  976934	      1280 ns/op	     928 B/op	       3 allocs/op
BenchmarkSlugify-12    	  931020	      1280 ns/op	     928 B/op	       3 allocs/op
BenchmarkSlugify-12    	  997170	      1255 ns/op	     928 B/op	       3 allocs/op
```

Колонки: имя с суффиксом `GOMAXPROCS`, число итераций, время на операцию, байты и число аллокаций на операцию
(последние две — от `-benchmem` или `b.ReportAllocs()`). `-run '^$'` отключает обычные тесты, `-cpu 1,4,8` прогоняет с
разным `GOMAXPROCS`, `b.RunParallel` измеряет код под конкуренцией.

Один прогон ничего не доказывает: разброс между запусками легко превышает эффект оптимизации. Сравнивают серии через
`benchstat` (`go install golang.org/x/perf/cmd/benchstat@latest`): минимум 10 прогонов до и после, лучше — чередуя.

```bash
benchstat old.txt new.txt
```

Пример вывода из документации `benchstat`:

```text
                      │   old.txt   │               new.txt               │
                      │   sec/op    │   sec/op     vs base                │
Encode/format=json-48   1.718µ ± 1%   1.423µ ± 1%  -17.20% (p=0.000 n=10)
Encode/format=gob-48    3.066µ ± 0%   3.070µ ± 2%        ~ (p=0.446 n=10)
geomean                 2.295µ        2.090µ        -8.94%
```

Значение — медиана, `± 1%` — ширина 95% доверительного интервала, `p` — результат U-критерия Манна — Уитни (порог
0,05), `n` — число замеров. Знак `~` означает, что статистически значимой разницы нет: такую «оптимизацию» мержить не
за что. Подход к измерениям — в [Benchmarking](../../../fundamentals/performance/benchmarking/index.md).

### testing/synctest

С Go 1.25 пакет `testing/synctest` позволяет тестировать код с таймерами и горутинами без реального ожидания:
внутри `synctest.Test` время виртуальное и прыгает вперёд, когда все горутины «пузыря» заблокированы.

```go
package wait

import (
	"context"
	"testing"
	"testing/synctest"
	"time"
)

func waitReady(ctx context.Context, ready <-chan struct{}) error {
	select {
	case <-ready:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func TestWaitReadyTimeout(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		ctx, cancel := context.WithTimeout(t.Context(), time.Hour)
		defer cancel()

		start := time.Now()
		err := waitReady(ctx, make(chan struct{}))

		if err != context.DeadlineExceeded {
			t.Fatalf("err = %v", err)
		}
		if elapsed := time.Since(start); elapsed != time.Hour {
			t.Fatalf("elapsed = %v", elapsed)
		}
	})
}
```

Тест проверяет часовой таймаут и выполняется за миллисекунды. Это замена `time.Sleep` в тестах и самодельным
интерфейсам `Clock`.

## httptest

`net/http/httptest` покрывает два случая. `NewRecorder` — вызвать обработчик напрямую, без сети: быстро и достаточно
для большинства тестов обработчиков. `NewServer` — поднять настоящий HTTP-сервер на случайном порту: для тестов
клиента, middleware и всего, что зависит от транспорта.

```go
package api

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
)

func newMux() *http.ServeMux {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /items/{id}", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]string{"id": r.PathValue("id")})
	})
	return mux
}

func TestHandlerWithRecorder(t *testing.T) {
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/items/42", nil)
	newMux().ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d", rec.Code)
	}
	var body map[string]string
	if err := json.NewDecoder(rec.Body).Decode(&body); err != nil {
		t.Fatal(err)
	}
	if body["id"] != "42" {
		t.Errorf("id = %q", body["id"])
	}
}

func TestClientAgainstServer(t *testing.T) {
	srv := httptest.NewServer(newMux())
	t.Cleanup(srv.Close)

	resp, err := srv.Client().Get(srv.URL + "/items/7")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()

	data, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	if string(data) != "{\"id\":\"7\"}\n" {
		t.Errorf("body = %q", data)
	}

	post, err := srv.Client().Post(srv.URL+"/items/7", "text/plain", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer post.Body.Close()
	if post.StatusCode != http.StatusMethodNotAllowed {
		t.Errorf("status = %d", post.StatusCode)
	}
}
```

Шаблон `"GET /items/{id}"` с методом и параметром пути — возможность `http.ServeMux` с Go 1.22; на `POST` такой
маршрут отвечает 405. `httptest.NewServer` так же используют, чтобы подменить внешний API: клиенту передают
`srv.URL` вместо боевого адреса.

## pprof

pprof — семплирующий профайлер, встроенный в рантайм. Профили:

| Профиль | Что показывает | Включён по умолчанию |
|---------|----------------|----------------------|
| `profile` (CPU) | где тратится процессорное время (не ожидание) | по запросу |
| `heap` | живые объекты (`inuse_space`) и всё аллоцированное (`alloc_space`) | да, семплирование |
| `allocs` | тот же профиль, по умолчанию показан `alloc_space` | да |
| `goroutine` | стеки всех горутин | да |
| `goroutineleak` | горутины, которые не могут быть разбужены (Go 1.27) | да |
| `block` | где горутины ждут на каналах и примитивах `sync` | нет: `runtime.SetBlockProfileRate` |
| `mutex` | кто держит мьютексы, за которые идёт борьба | нет: `runtime.SetMutexProfileFraction` |
| `threadcreate` | стеки, создавшие потоки ОС | да |

### Как снять

Из теста или бенчмарка — флагами:

```bash
go test -run '^$' -bench=. -cpuprofile cpu.out -memprofile mem.out .
```

Из работающего сервиса — через `net/http/pprof`. Импорт регистрирует обработчики `/debug/pprof/` в
`http.DefaultServeMux`, поэтому pprof вешают на отдельный порт, слушающий только localhost или внутреннюю сеть, а
приложение обслуживает собственный mux:

```go
package main

import (
	"crypto/sha256"
	"fmt"
	"log"
	"net/http"
	_ "net/http/pprof"
	"runtime"
	"sync"
)

var (
	mu    sync.Mutex
	cache = map[string][32]byte{}
)

func hash(w http.ResponseWriter, r *http.Request) {
	key := r.URL.Query().Get("q")
	sum := sha256.Sum256([]byte(key))
	for range 2000 {
		sum = sha256.Sum256(sum[:])
	}
	mu.Lock()
	cache[key] = sum
	mu.Unlock()
	fmt.Fprintf(w, "%x\n", sum[:4])
}

func main() {
	runtime.SetBlockProfileRate(10_000)
	runtime.SetMutexProfileFraction(100)

	go func() {
		log.Println(http.ListenAndServe("localhost:6060", nil))
	}()

	app := http.NewServeMux()
	app.HandleFunc("GET /hash", hash)
	log.Fatal(http.ListenAndServe("localhost:8080", app))
}
```

`SetBlockProfileRate(10_000)` — в среднем одно событие на 10 мкс блокировки; `SetMutexProfileFraction(100)` — каждое
сотое событие конкуренции за мьютекс. Значение `1` записывает всё и заметно дороже.

```bash
go tool pprof 'http://localhost:6060/debug/pprof/profile?seconds=30'
go tool pprof http://localhost:6060/debug/pprof/heap
go tool pprof http://localhost:6060/debug/pprof/mutex
curl -s 'http://localhost:6060/debug/pprof/goroutine?debug=1'
curl -s -o trace.out 'http://localhost:6060/debug/pprof/trace?seconds=5'
```

По документации, профилировать в production безопасно, но CPU-профиль стоит ресурсов; снимать по одному профилю
за раз. Эндпоинты pprof наружу не публикуют: они раскрывают исходные пути, аргументы командной строки и позволяют
нагрузить сервис.

### Как прочитать

`go tool pprof -http=:8081 cpu.out` открывает веб-интерфейс (с Go 1.26 — сразу flame graph, см.
[Flame Graphs](../../../fundamentals/performance/profiling/flame-graphs/index.md)). В терминале — `-top` и `-list`.
CPU-профиль бенчмарка `Slugify`:

```bash
go tool pprof -top -nodecount=8 cpu.out
```

```text
Duration: 3.70s, Total samples = 4210ms (113.89%)
Showing nodes accounting for 3310ms, 78.62% of 4210ms total
      flat  flat%   sum%        cum   cum%
    1480ms 35.15% 35.15%     1910ms 45.37%  strings.FieldsFunc
     660ms 15.68% 50.83%     1170ms 27.79%  strings.ToLower
     400ms  9.50% 60.33%      700ms 16.63%  strings.(*Builder).WriteString (inline)
     250ms  5.94% 66.27%      250ms  5.94%  runtime.memmove
     180ms  4.28% 70.55%      180ms  4.28%  example.com/check/tmp/slug.Slugify.func1
     160ms  3.80% 74.35%      710ms 16.86%  strings.Join
```

- `flat` — время в самой функции, `cum` — вместе со всем, что она вызвала. Большой `cum` при маленьком `flat` —
  функция-диспетчер; оптимизировать нужно то, что у неё внутри.
- `Total samples` больше `Duration` (113%) — работало больше одного ядра (здесь — GC в фоне).
- Высокие `runtime.mallocgc`, `runtime.memmove`, `runtime.gcBgMarkWorker` — признак, что время уходит на аллокации;
  тогда смотрят профиль памяти.

Профиль памяти с привязкой к строкам:

```bash
go tool pprof -sample_index=alloc_space -list 'Slugify$' mem.out
```

```text
         0     2.51GB (flat, cum) 99.84% of Total
         .          .      8:func Slugify(s string) string {
         .     1.98GB      9:	fields := strings.FieldsFunc(strings.ToLower(s), func(r rune) bool {
         .          .     10:		return !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9')
         .          .     11:	})
         .   548.10MB     12:	return strings.Join(fields, "-")
         .          .     13:}
```

Какой индекс выбирать у heap-профиля: `inuse_space` — что сейчас удерживается (поиск утечки: снять два профиля с
интервалом и сравнить `go tool pprof -base old.heap new.heap`); `alloc_space` — всё выделенное с запуска (поиск
источника нагрузки на GC). Профиль `goroutine` читают по числу в начале группы: `goroutine profile: total 4`, дальше
`N @ ...` — сколько горутин стоит на одном и том же стеке (поиск утечек — в [Concurrency](../concurrency/index.md)).

### go tool trace

Execution tracer записывает события рантайма: запуск и остановку каждой горутины, syscalls, циклы GC, размер кучи.
Снимают его флагом `go test -trace trace.out`, эндпоинтом `/debug/pprof/trace?seconds=5` или пакетом `runtime/trace`;
смотрят командой `go tool trace trace.out` (с Go 1.27 `-http=:6060` слушает только localhost).

Профиль отвечает на вопрос «где тратится CPU», trace — «почему код не работал»: горутины ждут планировщика, упираются
в один мьютекс, останавливаются на GC, плохо распараллелены. Для поиска горячих функций trace не годится. Для редких
событий с Go 1.25 есть `runtime/trace.FlightRecorder`: кольцевой буфер в памяти, из которого по событию сохраняют
последние секунды трассы.

## См. также

- [Scheduler and Memory](../scheduler-and-memory/index.md) — что стоит за `mallocgc` и `gcBgMarkWorker` в профиле.
- [CPU Profiling](../../../fundamentals/performance/profiling/cpu-profiling/index.md),
  [Memory Profiling](../../../fundamentals/performance/profiling/memory-profiling/index.md).
- [Mocking](../../../testing/mocking/index.md) — в Go подмену обычно делают маленьким интерфейсом и fake-структурой.

## Источники

- [Package testing](https://pkg.go.dev/testing) — `B.Loop`, subtests, `Parallel`, `Cleanup`, fuzzing.
- [Go Fuzzing](https://go.dev/doc/security/fuzz/) — требования к fuzz-тестам, вывод, corpus.
- [benchstat](https://pkg.go.dev/golang.org/x/perf/cmd/benchstat) — статистика и формат вывода.
- [Diagnostics](https://go.dev/doc/diagnostics) — профили, trace, профилирование в production.
- [Package net/http/pprof](https://pkg.go.dev/net/http/pprof) — эндпоинты и параметры.
- [Go 1.24 Release Notes](https://go.dev/doc/go1.24) — `B.Loop`, `T.Context`.
- [Go 1.25 Release Notes](https://go.dev/doc/go1.25) — `testing/synctest`, `FlightRecorder`.
- [Go 1.26 Release Notes](https://go.dev/doc/go1.26) и [Go 1.27 Release Notes](https://go.dev/doc/go1.27) — `B.Loop` и
  inlining, flame graph по умолчанию, `go tool trace -http`.
