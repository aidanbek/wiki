# Types and Interfaces

Система типов Go глазами того, кто привык к классам: структуры и встраивание вместо наследования, методы и receiver,
неявные интерфейсы, generics, устройство slice и map. К каждой теме — ловушка, на которую наступают в первые месяцы.
Все примеры проверены на Go 1.27.1.

## Структуры и встраивание

В Go нет классов и наследования. Есть структуры, методы на любых именованных типах и встраивание (embedding): поле без
имени, чьи поля и методы «поднимаются» на внешний тип. Это композиция с синтаксическим сахаром, а не наследование:
внешний тип не становится подтипом встроенного, и переопределения в смысле ООП нет.

```go
package main

import "fmt"

type Logger struct{ prefix string }

func (l Logger) Log(msg string) { fmt.Println(l.prefix + msg) }

type Base struct{}

func (Base) Name() string       { return "base" }
func (b Base) Describe() string { return "I am " + b.Name() }

type Service struct {
	Logger
	Base
}

func (Service) Name() string { return "service" }

func main() {
	s := Service{Logger: Logger{prefix: "[svc] "}}
	s.Log("started")
	fmt.Println(s.Name())
	fmt.Println(s.Describe())
}
```

```text
[svc] started
service
I am base
```

Третья строка — главная ловушка для пришедших из PHP. `Service.Name` затеняет `Base.Name`, но `Describe` объявлен на
`Base`, его receiver — `Base`, и он вызывает `Base.Name`. Позднего связывания (`static::`, виртуальных методов) нет:
встроенный тип ничего не знает о том, куда его встроили. Паттерн Template Method через встраивание не работает — его
заменяют интерфейсом или полем-функцией, которые передают явно.

Когда встраивать: чтобы получить реализацию интерфейса целиком (`sync.Mutex` в структуре, обёртка над
`http.ResponseWriter`). Когда не встраивать: в публичных типах, если не хочешь, чтобы все методы встроенного типа
стали частью твоего API, — тогда обычное именованное поле.

Конструкторов тоже нет. Принято, чтобы zero value типа было рабочим (`var buf bytes.Buffer`, `var mu sync.Mutex`); если
это невозможно — функция `NewX(...)`, которая возвращает готовое значение.

## Методы и receiver

Receiver — обычный аргумент. Value receiver получает копию, pointer receiver — указатель.

```go
package main

import "fmt"

type Counter struct{ n int }

func (c Counter) IncValue()    { c.n++ }
func (c *Counter) IncPointer() { c.n++ }

type Incrementer interface{ IncPointer() }

func main() {
	c := Counter{}
	c.IncValue()
	c.IncPointer()
	fmt.Println(c.n)

	var i Incrementer = &c
	i.IncPointer()
	fmt.Println(c.n)
}
```

Вывод: `1` и `2` — `IncValue` изменил копию. Вызов `c.IncPointer()` на адресуемой переменной компилятор сам
переписывает в `(&c).IncPointer()`. Но в набор методов (method set) типа `Counter` методы с pointer receiver не входят,
поэтому `var i Incrementer = c` не компилируется:

```text
cannot use c (variable of struct type Counter) as Incrementer value in variable declaration:
Counter does not implement Incrementer (method IncPointer has pointer receiver)
```

Как выбирать (по Go FAQ):

- Метод меняет receiver — только pointer.
- В структуре есть `sync.Mutex` или другое некопируемое поле — pointer.
- Структура большая — pointer дешевле копии.
- Маленькие неизменяемые значения (`time.Time`, координаты, деньги) — value.
- Не смешивать: если хотя бы один метод типа требует pointer receiver, остальные тоже делают pointer.

## Интерфейсы

Интерфейс — набор методов. Тип реализует интерфейс неявно: достаточно иметь эти методы, слова `implements` нет.
Следствия, которые меняют проектирование по сравнению с PHP:

- Интерфейс объявляет потребитель, а не поставщик. Пакету нужен «кто-то, умеющий `FindUser`» — он объявляет у себя
  интерфейс из одного метода, и любой тип с таким методом подходит, не зная об этом интерфейсе.
- Интерфейсы маленькие: один-два метода (`io.Reader`, `io.Writer`, `fmt.Stringer`, `error`). Чем меньше методов, тем
  больше типов подходит и тем проще подмена в тесте.
- «Accept interfaces, return structs»: функция принимает минимальный интерфейс, а возвращает конкретный тип. Вернув
  интерфейс, ты заранее решаешь за вызывающего, какие методы ему доступны, и теряешь возможность добавить метод без
  поломки реализаций.
- Интерфейс «на будущее» при единственной реализации не нужен: его всегда можно ввести позже, не трогая реализацию.

```go
package main

import (
	"errors"
	"fmt"
)

type User struct {
	ID   int
	Name string
}

type userFinder interface {
	FindUser(id int) (User, error)
}

type Greeter struct{ users userFinder }

func NewGreeter(users userFinder) *Greeter { return &Greeter{users: users} }

func (g *Greeter) Greet(id int) (string, error) {
	u, err := g.users.FindUser(id)
	if err != nil {
		return "", fmt.Errorf("greet user %d: %w", id, err)
	}
	return "Hello, " + u.Name, nil
}

type memoryStore map[int]User

func (m memoryStore) FindUser(id int) (User, error) {
	u, ok := m[id]
	if !ok {
		return User{}, errors.New("user not found")
	}
	return u, nil
}

var _ userFinder = memoryStore(nil)

func main() {
	g := NewGreeter(memoryStore{1: {ID: 1, Name: "Ada"}})
	fmt.Println(g.Greet(1))
	fmt.Println(g.Greet(2))
}
```

Строка `var _ userFinder = memoryStore(nil)` — проверка на этапе компиляции, что тип реализует интерфейс; её ставят
рядом с типом, когда реализация и интерфейс живут в разных пакетах.

### nil-интерфейс с ненулевым типом

Значение интерфейса — пара «тип, значение». Оно равно `nil`, только когда пусты оба. Nil-указатель конкретного типа,
положенный в интерфейс, даёт пару «`*T`, nil» — и она не равна `nil`.

```go
package main

import "fmt"

type ValidationError struct{ Field string }

func (e *ValidationError) Error() string { return "invalid " + e.Field }

func validateBad(name string) error {
	var err *ValidationError
	if name == "" {
		err = &ValidationError{Field: "name"}
	}
	return err
}

func validateGood(name string) error {
	if name == "" {
		return &ValidationError{Field: "name"}
	}
	return nil
}

func main() {
	fmt.Println(validateBad("bob") == nil)
	fmt.Println(validateGood("bob") == nil)
	fmt.Printf("%T\n", validateBad("bob"))
}
```

```text
false
true
*main.ValidationError
```

`validateBad` всегда возвращает «ошибку», и `if err != nil` у вызывающего срабатывает на успешном пути. Правила:
функция объявляет тип результата `error`, а не `*MyError`; на успешном пути пишут буквальное `return nil`; переменную
конкретного типа ошибки не возвращают как `error`.

## Generics

Type parameters появились в Go 1.18. Constraint — интерфейс, описывающий допустимые типы: `any`, `comparable`,
`cmp.Ordered` или свой набор типов через `|`; `~int` означает «любой тип, чей базовый тип — `int`».

```go
package main

import (
	"fmt"
	"slices"
)

type Number interface {
	~int | ~int64 | ~float64
}

func Sum[T Number](xs []T) T {
	var total T
	for _, x := range xs {
		total += x
	}
	return total
}

func Map[T, U any](xs []T, f func(T) U) []U {
	out := make([]U, 0, len(xs))
	for _, x := range xs {
		out = append(out, f(x))
	}
	return out
}

type Set[T comparable] map[T]struct{}

func (s Set[T]) Add(v T)      { s[v] = struct{}{} }
func (s Set[T]) Has(v T) bool { _, ok := s[v]; return ok }

type Cents int

func main() {
	fmt.Println(Sum([]Cents{100, 250}), Sum([]float64{1.5, 2}))
	fmt.Println(Map([]int{1, 2, 3}, func(i int) string { return fmt.Sprint(i * i) }))

	s := Set[string]{}
	s.Add("go")
	fmt.Println(s.Has("go"), s.Has("php"))
	fmt.Println(slices.Max([]int{3, 9, 4}))
}
```

Вывод: `350 3.5`, `[1 4 9]`, `true false`, `9`.

Когда generics уместны (по статье «When To Use Generics»):

- функции над slice, map и каналами с любым типом элемента — и сначала стоит проверить пакеты `slices` и `maps`
  стандартной библиотеки (Go 1.21), там это уже есть;
- контейнеры общего назначения: множество, дерево, кэш, очередь;
- один и тот же код, который иначе пришлось бы копировать для нескольких типов.

Когда нет:

- нужно только вызвать метод значения — это обычный интерфейс (`io.Reader`), type parameter ничего не добавит;
- реализация отличается для каждого типа — интерфейс с разными реализациями;
- «на всякий случай»: совет авторов языка — писать обычный код и вводить type parameter, когда видишь, что пишешь
  одно и то же в третий раз.

Ограничения: у интерфейсных методов не может быть своих type parameters. До Go 1.27 их не могло быть и у обычных
методов (только у типа); с Go 1.27 метод может объявлять собственные type parameters, но такой метод не может
реализовывать метод интерфейса.

## Slices изнутри

Slice — заголовок из трёх слов: указатель на массив, длина (`len`) и ёмкость (`cap`). Присваивание и передача в
функцию копируют заголовок, а не данные: два slice могут смотреть в один массив. `append` пишет в свободную ёмкость
того же массива, а если её не хватает — выделяет новый массив и копирует. Отсюда вся aliasing-путаница.

```go
package main

import (
	"fmt"
	"slices"
)

func main() {
	a := make([]int, 3, 10)
	b := append(a, 4)
	c := append(a, 5)
	fmt.Println(b[3], c[3])

	base := []int{1, 2, 3, 4, 5}
	head := base[:2]
	head = append(head, 99)
	fmt.Println(base)

	safe := base[:2:2]
	safe = append(safe, 100)
	fmt.Println(base, safe)

	clone := slices.Clone(base[:2])
	clone[0] = -1
	fmt.Println(base[0], len(clone))

	var empty []int
	empty = append(empty, 1)
	fmt.Println(empty, len(empty))
}
```

```text
5 5
[1 2 99 4 5]
[1 2 99 4 5] [1 2 100]
1 2
[1] 1
```

Что здесь происходит:

- `b` и `c` получены из одного `a` со свободной ёмкостью: оба `append` записали в одну и ту же ячейку, `b[3]`
  затёрто. Правило: результат `append` присваивают той же переменной (`s = append(s, x)`), а не двум разным.
- `append` к подслайсу `base[:2]` перезаписал `base[2]`. Тот, кто получил подслайс, может испортить чужие данные.
- Полное slice-выражение `base[:2:2]` ограничивает ёмкость, и `append` вынужден выделить новый массив. Так отдают
  подслайс наружу; альтернатива — `slices.Clone`.
- `nil`-slice — рабочее пустое значение: `len`, `range` и `append` с ним работают, `make` заранее не нужен.

Ещё две ловушки. Подслайс удерживает весь исходный массив: `header := bigFile[:16]` не даст GC освободить мегабайты —
копируй нужное (`slices.Clone`, `bytes.Clone`). И функция, получившая slice, может менять элементы, но не длину у
вызывающего: `append` внутри функции меняет локальную копию заголовка, поэтому новый slice нужно вернуть.

## Maps изнутри

Map — указатель на хэш-таблицу рантайма (с Go 1.24 реализация на Swiss Tables). Копирование map-переменной копирует
указатель, поэтому изменения видны всем владельцам.

```go
package main

import (
	"fmt"
	"maps"
	"slices"
)

type Stock struct{ Qty int }

func main() {
	m := map[string]Stock{"bolt": {Qty: 1}, "nut": {Qty: 7}}
	s := m["bolt"]
	s.Qty++
	m["bolt"] = s

	v, ok := m["washer"]
	fmt.Println(v.Qty, ok)

	for _, k := range slices.Sorted(maps.Keys(m)) {
		fmt.Println(k, m[k].Qty)
	}

	var nilMap map[string]int
	fmt.Println(nilMap["x"], len(nilMap))
	defer func() { fmt.Println("recovered:", recover()) }()
	nilMap["x"] = 1
}
```

```text
0 false
bolt 2
nut 7
0 0
recovered: assignment to entry in nil map
```

- Порядок обхода `for range` по map не определён и намеренно рандомизирован рантаймом: тест, зависящий от порядка,
  будет падать через раз. Нужен порядок — сортируй ключи (`slices.Sorted(maps.Keys(m))`, Go 1.23).
- Чтение отсутствующего ключа возвращает zero value; отличить «нет ключа» от «значение 0» можно только формой
  `v, ok := m[k]`.
- Элемент map не адресуем: `m["bolt"].Qty++` не компилируется (`cannot assign to struct field m["bolt"].Qty in map`).
  Либо читают, меняют и записывают обратно, как в примере, либо хранят указатели (`map[string]*Stock`).
- Чтение из `nil`-map работает, запись — panic. Map создают через `make` или литерал.
- Map не потокобезопасен: одновременная запись из двух горутин завершает процесс с
  `fatal error: concurrent map writes`. Защита — `sync.Mutex` рядом с map (см. [Concurrency](../concurrency/index.md)).
- Ключом может быть любой comparable-тип, включая структуры и массивы; slice, map и функции — нет.

## См. также

- [Errors](../errors/index.md) — интерфейс `error` и типы ошибок.
- [PHP → Go](../php-to-go/index.md) — соответствия с классами и интерфейсами PHP.
- [Dependency Injection](../../../fundamentals/design-patterns/dependency-management/dependency-injection/index.md) —
  constructor injection, на котором держится «accept interfaces».
- [PHP: OOP](../../php/oop/index.md) — та же тема со стороны PHP.

## Источники

- [Go FAQ](https://go.dev/doc/faq) — nil error, выбор receiver, отсутствие наследования.
- [When To Use Generics](https://go.dev/blog/when-generics) — когда type parameters уместны.
- [Go Slices: usage and internals](https://go.dev/blog/slices-intro) — заголовок slice, общий массив, удержание памяти.
- [Go 1.24 Release Notes](https://go.dev/doc/go1.24) — map на Swiss Tables.
- [Go 1.27 Release Notes](https://go.dev/doc/go1.27) — generic methods.
