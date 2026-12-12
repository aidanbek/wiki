# Errors

Ошибки в Go — обычные значения, которые функция возвращает последним результатом. Исключений нет; `panic` существует,
но для другого. Страница — о том, как ошибки оборачивать и проверять, когда sentinel, а когда тип, где уместен `panic`,
какие ловушки у `defer` и что меняется в проектировании по сравнению с исключениями PHP. Примеры проверены на Go 1.27.1.

## Ошибка — это значение

`error` — встроенный интерфейс с одним методом `Error() string`. Функция, которая может не справиться, возвращает
`(T, error)`; вызывающий обязан решить, что делать, прямо в месте вызова. С ошибкой можно сделать одно из трёх:

- обработать (повторить, взять значение по умолчанию, вернуть 404) — и не передавать дальше;
- вернуть выше, добавив контекст: `fmt.Errorf("load order %d: %w", id, err)`;
- залогировать и продолжить — но только один раз и только там, где ошибка обрабатывается. «Залогировал и вернул» даёт
  одну ошибку в логах пять раз с разными стеками.

Контекст добавляют словами о том, что делала эта функция, без «failed to» и без повторения текста вложенной ошибки:
цепочка `handle request: load order 42: not found` читается слева направо как путь вызова. Стек-трейса в ошибке нет —
его роль играет эта цепочка.

## Wrapping: `%w`, `Is`, `As`, `Join`

`fmt.Errorf` с глаголом `%w` возвращает ошибку, которая помнит вложенную (метод `Unwrap`). Цепочку проверяют:

- `errors.Is(err, target)` — есть ли в цепочке ошибка, равная `target` (замена `err == ErrX`);
- `errors.As(err, &target)` — есть ли в цепочке ошибка данного типа, с присваиванием (замена type assertion);
- `errors.AsType[T](err)` (Go 1.26) — то же, что `As`, но generic-функцией: без заранее объявленной переменной и
  без возможности передать не тот указатель;
- `errors.Join(errs...)` (Go 1.20) — объединить несколько ошибок в одну; `Is`/`As` обходят все ветки, `nil`-аргументы
  отбрасываются, а если все `nil` — результат `nil`.

```go
package main

import (
	"errors"
	"fmt"
)

var ErrNotFound = errors.New("not found")

type ValidationError struct {
	Field  string
	Reason string
}

func (e *ValidationError) Error() string {
	return fmt.Sprintf("%s: %s", e.Field, e.Reason)
}

func findOrder(id int) error {
	if id <= 0 {
		return &ValidationError{Field: "id", Reason: "must be positive"}
	}
	return fmt.Errorf("order %d: %w", id, ErrNotFound)
}

func handle(id int) error {
	if err := findOrder(id); err != nil {
		return fmt.Errorf("handle request: %w", err)
	}
	return nil
}

func main() {
	err := handle(42)
	fmt.Println(err)
	fmt.Println(errors.Is(err, ErrNotFound), err == ErrNotFound)

	err = handle(-1)
	var ve *ValidationError
	if errors.As(err, &ve) {
		fmt.Println("field:", ve.Field)
	}
	if ve, ok := errors.AsType[*ValidationError](err); ok {
		fmt.Println("reason:", ve.Reason)
	}

	joined := errors.Join(handle(42), handle(-1))
	fmt.Println(errors.Is(joined, ErrNotFound))
}
```

```text
handle request: order 42: not found
true false
field: id
reason: must be positive
true
```

Сравнение `err == ErrNotFound` ложно для обёрнутой ошибки — поэтому после появления wrapping (Go 1.13) ошибки
сравнивают только через `errors.Is`.

### Оборачивать или нет

`%w` делает вложенную ошибку частью API: вызывающий может написать `errors.Is(err, sql.ErrNoRows)`, и после этого
сменить хранилище, не сломав его, уже нельзя. Правило из блога Go:

- оборачивай через `%w`, если вызывающему полезно и допустимо знать о вложенной ошибке (ошибка `io.Reader`, который
  он сам передал; собственный sentinel пакета);
- скрывай деталь реализации через `%v` или переводи в свою ошибку: репозиторий возвращает `ErrNotFound`, а не
  `sql.ErrNoRows`.

## Sentinel или тип

| | Sentinel (`var ErrNotFound = errors.New(...)`) | Тип (`type ValidationError struct{...}`) |
|---|---|---|
| Проверка | `errors.Is` | `errors.As` / `errors.AsType` |
| Что несёт | только факт | данные: поле, код, лимит, время повтора |
| Когда | фиксированное состояние: не найдено, уже существует, таймаут | вызывающему нужны детали, чтобы среагировать |

Сравнивать ошибки по тексту (`strings.Contains(err.Error(), "not found")`) нельзя: текст — не контракт. Третий
вариант, когда важна не конкретная ошибка, а её свойство, — проверка поведения через маленький интерфейс
(`interface{ Timeout() bool }`, как у `net.Error`).

Тип ошибки с pointer receiver возвращают как `error` только через явный `return nil` на успешном пути — иначе
получится не-nil интерфейс с nil-указателем (разбор — в
[Types and Interfaces](../types-and-interfaces/index.md#nil-интерфейс-с-ненулевым-типом)). `go vet` в Go 1.27
дополнительно ругается на `%w` с операндом типа `*E`, когда `error` реализует `E`, — это почти всегда скрытая ошибка.

## panic и recover

`panic` разматывает стек горутины, выполняя отложенные функции; если никто не вызвал `recover`, процесс завершается с
кодом 2 и стеком всех горутин. Это не механизм обработки ошибок, а аварийная остановка.

Когда `panic` уместен:

- нарушен инвариант программы, продолжать бессмысленно: недостижимая ветка `switch`, индекс за границей;
- ошибка программиста на старте: `regexp.MustCompile`, `template.Must`, невалидная конфигурация в `main`.

Когда нет: всё, что может случиться при корректной программе, — нет файла, таймаут сети, невалидный ввод
пользователя. Это возвращаемая ошибка. Конвенция стандартной библиотеки: даже если пакет использует `panic` внутри,
наружу его API отдаёт обычные `error`.

`recover` работает только внутри отложенной функции и только в той горутине, где случилась паника. Его ставят на
границах: HTTP-middleware (сервер `net/http` сам перехватывает панику обработчика и не даёт упасть процессу), воркер
очереди, запуск плагина — чтобы одна сломанная задача не убила остальные. После `recover` состояние, которое меняла
упавшая функция, может быть несогласованным: мьютекс отпустит `defer`, а вот инварианты данных никто не восстановит.

## defer и его ловушки

Три правила: аргументы отложенного вызова вычисляются в момент `defer`; отложенные вызовы выполняются в порядке LIFO
после `return`; отложенная функция может читать и менять именованные результаты.

```go
package main

import (
	"errors"
	"fmt"
	"os"
	"time"
)

func evalOrder() {
	x := 1
	defer fmt.Println("deferred arg:", x)
	defer func() { fmt.Println("closure sees:", x) }()
	x = 2
}

func lifo() {
	for i := range 3 {
		defer fmt.Print(i, " ")
	}
}

func writeFile(path string, data []byte) (err error) {
	f, err := os.Create(path)
	if err != nil {
		return err
	}
	defer func() {
		err = errors.Join(err, f.Close())
	}()
	_, err = f.Write(data)
	return err
}

func timed() {
	start := time.Now()
	defer func() { fmt.Println("measured:", time.Since(start) >= time.Millisecond) }()
	time.Sleep(time.Millisecond)
}

func main() {
	evalOrder()
	lifo()
	fmt.Println()
	fmt.Println(writeFile("/nonexistent-dir/x", nil) != nil)
	timed()
}
```

```text
closure sees: 2
deferred arg: 1
2 1 0 
true
measured: true
```

Ловушки:

- **Аргументы вычисляются сразу.** `defer fmt.Println(x)` запомнил `1`. По той же причине
  `defer log.Println(time.Since(start))` измеряет ноль — нужно замыкание, как в `timed`; с Go 1.22 это ловит `go vet`.
- **`defer` в цикле.** Отложенные вызовы копятся до выхода из функции: цикл по тысяче файлов с `defer f.Close()` держит
  тысячу дескрипторов. Тело цикла выносят в отдельную функцию.
- **Потерянная ошибка `Close`.** `defer f.Close()` при записи в файл молча теряет ошибку сброса буфера. Для записи —
  именованный результат и `errors.Join`, как в `writeFile`; для чтения `defer f.Close()` достаточно.
- **`defer` до проверки ошибки.** `f, err := os.Open(p); defer f.Close()` до `if err != nil` — вызов метода на `nil`.
  Сначала проверка, потом `defer`.
- **`recover` не в той функции.** `recover` срабатывает только при прямом вызове из отложенной функции; вызов из
  вспомогательной функции, которую вызвала отложенная, вернёт `nil`.

## Ошибки в горутинах

У горутины нет возвращаемого значения, а паника в ней роняет весь процесс — `recover` в `main` или в запустившей
функции её не поймает. Ошибку наружу передают через канал, общую переменную под мьютексом или `errgroup` (пример — в
[Concurrency](../concurrency/index.md)); паники перехватывают внутри самой горутины.

```go
package main

import (
	"fmt"
	"sync"
)

func safely(name string, fn func()) (err error) {
	defer func() {
		if r := recover(); r != nil {
			err = fmt.Errorf("%s panicked: %v", name, r)
		}
	}()
	fn()
	return nil
}

func main() {
	var m map[string]int
	fmt.Println(safely("job", func() { m["x"] = 1 }))

	errs := make(chan error, 2)
	var wg sync.WaitGroup
	for _, idx := range []int{1, 5} {
		wg.Go(func() {
			errs <- safely("worker", func() {
				s := []int{1, 2, 3}
				_ = s[idx]
			})
		})
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		fmt.Println(err)
	}
}
```

Программа печатает `job panicked: assignment to entry in nil map`, а затем в произвольном порядке `<nil>` и
`worker panicked: runtime error: index out of range [5] with length 3` — и не падает. Функция, переданная в
`sync.WaitGroup.Go`, паниковать не должна (это требование документации), поэтому обёртка обязательна.

## Сравнение с исключениями PHP

| | PHP | Go |
|---|---|---|
| Сигнал об ошибке | `throw`, невидим в сигнатуре | возвращаемое значение, видно в сигнатуре |
| Передача вверх | автоматически, пока не встретится `catch` | вручную: `if err != nil { return ..., err }` |
| Игнорирование | по умолчанию летит вверх | по умолчанию теряется, если не проверить (`errcheck` ловит) |
| Контекст | стек-трейс из коробки | цепочка `%w`, которую пишешь сам |
| Классификация | иерархия классов, `catch (NotFoundException $e)` | `errors.Is` / `errors.As` |
| Очистка | `finally`, деструкторы | `defer` |
| Фатальное | `Error`, `TypeError` | `panic` |

Что меняется в проектировании:

- **Путь ошибки — часть кода функции.** В PHP happy path читается сплошным текстом, а ошибки обрабатывает глобальный
  handler. В Go каждый вызов явно ветвится, и это заставляет решать на месте: что вернуть клиенту, что откатить.
- **Нет единого места «поймать всё».** Перевод ошибки в HTTP-ответ пишут один раз явно — в middleware или адаптере
  обработчика: `errors.Is(err, ErrNotFound)` → 404, `errors.AsType[*ValidationError]` → 422, остальное → 500 и лог.
- **Иерархии исключений не нужны.** Вместо дерева `DomainException → OrderException → OrderNotFoundException` —
  несколько sentinel-ошибок и один-два типа с данными на пакет.
- **Транзакции и откаты — через `defer`.** `defer tx.Rollback()` сразу после `Begin`; `Rollback` после успешного
  `Commit` ничего не делает и возвращает `sql.ErrTxDone`, который игнорируют.
- **Ошибки не используют для управления потоком.** «Не найдено» как ожидаемый результат часто удобнее вернуть как
  `(value, ok bool)` или `(*T, error)` с документированным sentinel, а не строить логику на `panic`/`recover`.

## См. также

- [Types and Interfaces](../types-and-interfaces/index.md) — nil-интерфейс и интерфейс `error`.
- [Concurrency](../concurrency/index.md) — `errgroup` и отмена по первой ошибке.
- [PHP → Go](../php-to-go/index.md) — остальные соответствия.

## Источники

- [Working with Errors in Go 1.13](https://go.dev/blog/go1.13-errors) — `Unwrap`, `Is`, `As`, `%w`, когда оборачивать.
- [Defer, Panic, and Recover](https://go.dev/blog/defer-panic-and-recover) — три правила `defer`, конвенция про `panic`.
- [Go FAQ](https://go.dev/doc/faq) — почему нет исключений, nil error.
- [Go 1.26 Release Notes](https://go.dev/doc/go1.26) — `errors.AsType`.
- [Go 1.27 Release Notes](https://go.dev/doc/go1.27) — проверка `%w` в `go vet`.
- [Go 1.22 Release Notes](https://go.dev/doc/go1.22) — `go vet` и `time.Since` в `defer`.
