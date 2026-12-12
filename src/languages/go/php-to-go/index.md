# PHP → Go

Карта соответствий для разработчика, который пишет на PHP 8 и Laravel/Symfony и осваивает Go. Синтаксис учится за
неделю; дольше всего мешают привычки, которые в PHP правильны, а в Go вредят. Примеры проверены на Go 1.27.1.

## Что чему соответствует

| PHP | Go | Что меняется |
|-----|----|--------------|
| Composer, `composer.json` + `composer.lock` | `go.mod` + `go.sum`, команда `go` | lock-файла нет: версии фиксирует `go.mod`, `go.sum` хранит хэши |
| Packagist | прокси `proxy.golang.org`, имя пакета = путь репозитория | центрального реестра имён нет |
| PSR-4 autoload, `namespace`, `use` | пакет = каталог, `import "module/path/pkg"` | один каталог — один пакет; циклические импорты запрещены |
| `public` / `protected` / `private` | заглавная буква — экспорт из пакета, строчная — нет | граница видимости — пакет, а не класс; `protected` нет |
| `class`, `extends` | `struct`, методы, встраивание | наследования и позднего связывания нет |
| `interface` + `implements` | `interface`, реализация неявная | интерфейс объявляет потребитель, обычно из 1–2 методов |
| `abstract class`, `trait` | встраивание, функции, generics | общий код — композицией |
| `__construct` | функция `NewX(...)` или рабочее zero value | конструкторов в языке нет |
| `null`, `?Type` | zero value; `*T` или `(value, ok)` для «нет значения» | у `int` и `string` нет `null`: `0` и `""` |
| `array` | slice `[]T`, map `map[K]V`, struct | три разных типа вместо одного |
| `enum` | `const` + `iota` на именованном типе | проверки исчерпывающих значений компилятором нет |
| `try` / `catch` / `throw` | возвращаемый `error`, `errors.Is` / `As` | ошибка — значение, проверяется на месте |
| `finally`, `__destruct` | `defer` | деструкторов нет, ресурсы закрывают явно |
| PHP-FPM: процесс на запрос, share-nothing | один долгоживущий процесс, горутина на запрос | память общая для всех запросов |
| nginx + FPM | `net/http` — сервер внутри приложения | бинарь сам слушает порт |
| DI-контейнер, autowiring | явный wiring в `main` | граф зависимостей — обычный код |
| Middleware Laravel | `func(http.Handler) http.Handler` | цепочка функций |
| PHPUnit, Mockery | `go test`, table-driven тесты, fake-структуры | раннер и бенчмарки встроены |
| PHPStan, PHP-CS-Fixer | компилятор, `go vet`, `golangci-lint`, `gofmt` | стиль один, не настраивается |
| Xdebug, Blackfire | `pprof`, `go tool trace`, Delve | профайлер встроен в рантайм |
| Очередь + воркеры (`queue:work`) | горутины внутри процесса; очередь — для надёжности | фоновая работа в памяти теряется при рестарте |
| `php artisan`, Symfony Console | `cmd/<имя>/main.go`, пакет `flag` | отдельный бинарь на команду |
| OPcache, прогрев | компиляция в машинный код заранее | деплой — один файл |

Подробнее по строкам: [Modules and Tooling](../modules-and-tooling/index.md),
[Types and Interfaces](../types-and-interfaces/index.md), [Errors](../errors/index.md),
[Concurrency](../concurrency/index.md), [Testing and Profiling](../testing-and-profiling/index.md).

## Долгоживущий процесс с общей памятью

Главное отличие — не язык, а модель исполнения. В PHP-FPM каждый запрос начинает с чистого листа: статические
свойства, синглтоны и утечки живут до конца запроса. В Go процесс работает неделями, а запросы исполняются
одновременно в разных горутинах одного адресного пространства. Отсюда:

- **Любая переменная уровня пакета и любое поле общего объекта — разделяемое состояние.** Запись в него из
  обработчика без синхронизации — data race.
- **Память не освобождается «сама в конце запроса».** Map, в который только добавляют, растёт до OOM.
- **Соединения живут между запросами.** Пул соединений с БД (`sql.DB`) и `http.Client` создают один раз в `main` и
  переиспользуют; создавать их в обработчике — ошибка.
- **Паника в горутине, которую ты запустил сам, роняет весь процесс** и все запросы в нём, а не один воркер FPM.
  (Панику в самом HTTP-обработчике сервер `net/http` перехватывает.)
- **Конфигурация читается один раз при старте**, а не на каждый запрос.

```go
package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync"
)

type visits struct {
	mu sync.Mutex
	n  map[string]int
}

func (v *visits) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	v.mu.Lock()
	v.n[r.URL.Path]++
	count := v.n[r.URL.Path]
	v.mu.Unlock()
	fmt.Fprint(w, count)
}

func main() {
	h := &visits{n: map[string]int{}}
	for range 3 {
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/cart", nil))
		fmt.Println(rec.Body.String())
	}
}
```

Вывод: `1`, `2`, `3` — состояние пережило запрос, чего в FPM без внешнего хранилища не бывает. Без мьютекса этот
обработчик под нагрузкой упадёт с `fatal error: concurrent map writes`. И это состояние одного экземпляра: при трёх
репликах сервиса счётчиков три, поэтому общие данные по-прежнему живут в Redis или базе.

Для тех, кто работал с Swoole, RoadRunner, FrankenPHP в worker-режиме или Laravel Octane, проблемы знакомы; в Go к ним
добавляется настоящая параллельность внутри одного процесса.

## Явный wiring в main вместо контейнера

В Go нет рефлексивного autowiring из коробки и нет привычки к нему. Зависимости передают в конструкторы руками, в
одном месте — в `main`. Граф зависимостей читается сверху вниз, ошибка в нём — ошибка компиляции, а не исключение
контейнера в runtime. Контейнеры и кодогенераторы (wire, fx) существуют, но начинают без них. Общая теория — в
[Dependency Injection](../../../fundamentals/design-patterns/dependency-management/dependency-injection/index.md) и
[Service Container](../../../fundamentals/design-patterns/dependency-management/service-container/index.md).

```go
package main

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"
)

type Clock interface{ Now() time.Time }

type systemClock struct{}

func (systemClock) Now() time.Time { return time.Now() }

type TimeHandler struct {
	clock Clock
	log   *slog.Logger
}

func NewTimeHandler(clock Clock, log *slog.Logger) *TimeHandler {
	return &TimeHandler{clock: clock, log: log}
}

func (h *TimeHandler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	h.log.InfoContext(r.Context(), "request", "path", r.URL.Path)
	w.Write([]byte(h.clock.Now().Format(time.RFC3339) + "\n"))
}

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))

	mux := http.NewServeMux()
	mux.Handle("GET /time", NewTimeHandler(systemClock{}, logger))

	srv := &http.Server{
		Addr:              "localhost:8080",
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
	}

	serveErr := make(chan error, 1)
	go func() { serveErr <- srv.ListenAndServe() }()

	select {
	case err := <-serveErr:
		logger.Error("server failed", "err", err)
		os.Exit(1)
	case <-ctx.Done():
	}

	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := srv.Shutdown(shutdownCtx); err != nil && !errors.Is(err, http.ErrServerClosed) {
		logger.Error("shutdown failed", "err", err)
	}
	logger.Info("stopped")
}
```

Это весь сервис: HTTP-сервер, маршрут, структурированный лог, внедрение зависимости и graceful shutdown по `SIGTERM` —
на стандартной библиотеке. В PHP остановкой воркеров занимаются FPM и nginx; в Go завершение — обязанность приложения:
перестать принимать новые соединения, дождаться текущих запросов (`Shutdown`), закрыть пул БД.

## Короткие различия, которые бьют в первый месяц

```go
package main

import (
	"encoding/json"
	"fmt"
)

type Item struct {
	SKU   string  `json:"sku"`
	Qty   int     `json:"qty"`
	Note  *string `json:"note,omitempty"`
	price int
}

func rename(tags []string) { tags[0] = "changed" }

func main() {
	var it Item
	fmt.Printf("%+v\n", it)

	if err := json.Unmarshal([]byte(`{"sku":"A1","price":500,"extra":true}`), &it); err != nil {
		panic(err)
	}
	out, err := json.Marshal(it)
	if err != nil {
		panic(err)
	}
	fmt.Println(string(out), it.price)

	tags := []string{"new"}
	rename(tags)
	fmt.Println(tags)

	a := [1]string{"new"}
	b := a
	b[0] = "copy"
	fmt.Println(a, b)

	s := "привет"
	fmt.Println(len(s), len([]rune(s)), s[:2] == "п")

	fmt.Println(7/2, 7.0/2, "1"+"1")
}
```

```text
{SKU: Qty:0 Note:<nil> price:0}
{"sku":"A1","qty":0} 0
[changed]
[new] [copy]
12 6 true
3 3.5 11
```

- **Zero value вместо `null`.** Необъявленных значений нет: `Qty` равно `0`, и по самому значению не понять, прислал
  ли клиент ноль или поле отсутствовало. Когда различие важно — указатель (`*int`) или отдельный флаг.
- **JSON привязан к структуре.** В JSON попадают только экспортируемые поля; `price` с маленькой буквы молча
  игнорируется и при чтении, и при записи. Неизвестные ключи (`extra`) по умолчанию тоже отбрасываются. Ассоциативный
  массив «что пришло, то и лежит» — это `map[string]any`, и им пользуются редко.
- **Slice передаётся ссылкой на данные, массив — копией.** PHP-массив при передаче ведёт себя как значение
  (copy-on-write); Go-slice — нет: `rename` изменил данные вызывающего. Массив фиксированной длины `[1]string`
  копируется.
- **Строка — байты.** `len("привет")` равно 12, срез `s[:2]` режет по байтам (здесь — ровно одна буква в UTF-8).
  Посимвольно — `[]rune(s)` или `for _, r := range s`; это аналог перехода со `strlen` на `mb_strlen`.
- **Нет неявных приведений.** `7/2` — целочисленное деление, `int` с `float64` и `int` с `string` не складываются без
  явного преобразования, `"1"+"1"` — конкатенация. Сравнение `==` всегда строгое.
- **Неиспользуемый импорт или локальная переменная — ошибка компиляции**, а не предупреждение линтера.

## Привычки PHP, которые вредят в Go

- **Искать фреймворк «как Laravel».** Стандартной библиотеки (`net/http`, `database/sql`, `encoding/json`, `log/slog`)
  хватает на типовой сервис; добавляют маршрутизатор или драйвер, а не всеобъемлющий каркас. С Go 1.22 `ServeMux`
  умеет методы и параметры пути.
- **Раскладка `Controllers/`, `Models/`, `Services/`, `Helpers/`.** Пакеты называют по предметной области; слои по
  типам порождают циклические импорты и пакеты `utils`.
- **Интерфейс на каждый класс и `XxxInterface` рядом с реализацией.** Интерфейс объявляют там, где его потребляют,
  и только когда реализаций больше одной или нужна подмена в тесте.
- **Геттеры и сеттеры на каждое поле.** Экспортируемое поле — нормальный API; метод пишут, когда есть инвариант. Геттер
  называют `Name()`, а не `GetName()`.
- **Цепочки наследования и базовый `AbstractService`.** Общий код — функция или встроенная структура.
- **Глотать ошибку: `result, _ := f()`.** Аналога «исключение само долетит до handler» нет: проигнорированная
  ошибка исчезает, а программа продолжает с zero value.
- **`panic` как `throw`.** Паника — для ошибок программиста, а не для «заказ не найден».
- **Active Record и магия.** `__get`, `__call`, фасады и глобальные хелперы не имеют аналогов; запрос к базе — явный
  вызов с `ctx` и SQL (или сгенерированным кодом), модель — обычная структура.
- **Глобальное состояние запроса.** `request()`, `auth()->user()`, `app()` из любого места заменяет `context.Context`,
  который передают первым аргументом по всей цепочке.
- **Забывать про таймауты.** `max_execution_time` нет. У `http.Client{}` таймаут по умолчанию нулевой, то есть
  бесконечный; у `http.Server` — тоже. Таймауты и дедлайны через `ctx` ставят явно на каждый внешний вызов.
- **Создавать клиентов на каждый запрос.** `sql.Open` и `&http.Client{}` в обработчике дают исчерпание соединений.
- **Считать, что память очистится.** Кэш в map без ограничения размера и горутины без условия завершения — утечки,
  которые в FPM скрывал конец запроса (и `pm.max_requests`).
- **Бороться с `gofmt` и `if err != nil`.** Стиль в Go не обсуждают; многословность обработки ошибок — осознанная цена
  за видимый путь ошибки.

## См. также

- [Go](../index.md) — остальные страницы раздела.
- [PHP](../../php/index.md) и [PHP Runtime](../../php/runtime/index.md) — модель исполнения PHP и долгоживущие
  рантаймы.
- [Scheduler and Memory](../scheduler-and-memory/index.md) — чем горутина отличается от воркера FPM.

## Источники

- [Go FAQ](https://go.dev/doc/faq) — почему нет исключений и наследования, стоимость горутин.
- [Go Modules Reference](https://go.dev/ref/mod) — `go.mod`, `go.sum`, прокси.
- [Organizing a Go module](https://go.dev/doc/modules/layout) — раскладка проекта.
- [Go 1.22 Release Notes](https://go.dev/doc/go1.22) — методы и wildcards в `ServeMux`.
- [Working with Errors in Go 1.13](https://go.dev/blog/go1.13-errors) — ошибки как значения.
- [Package context](https://pkg.go.dev/context) — правила передачи контекста.
