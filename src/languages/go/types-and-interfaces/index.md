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

### eface, iface и itab

«Пара» в рантайме — два машинных слова, и первое слово у пустого и непустого интерфейса разное
(`internal/abi/iface.go`):

```go
type EmptyInterface struct {
	Type *Type
	Data unsafe.Pointer
}

type NonEmptyInterface struct {
	ITab *ITab
	Data unsafe.Pointer
}

type ITab struct {
	Inter *InterfaceType
	Type  *Type
	Hash  uint32
	Fun   [1]uintptr
}
```

- `any` (eface) хранит указатель на описание конкретного типа и указатель на данные.
- Интерфейс с методами (iface) хранит указатель на `ITab` — запись для пары «интерфейс, конкретный тип». В ней
  `Inter` и `Type`, копия хэша типа для type switch и `Fun` — массив переменной длины с адресами методов
  конкретного типа в порядке методов интерфейса. `Fun[0] == 0` означает «тип интерфейс не реализует»: отрицательный
  результат тоже кэшируется.
- `Data` — всегда указатель. Значение, которое само не является указателем (структура, `int`, `string`), при
  упаковке в интерфейс копируется, и копия обычно уходит в кучу — отсюда аллокации на `any`-аргументах в горячем
  коде.

Откуда берётся itab. Для преобразования, типы которого известны при компиляции (`var w io.Writer = os.Stdout`),
itab создаёт компилятор и кладёт в бинарь. Для преобразований, известных только в рантайме (type assertion
`v.(io.Writer)`, интерфейс в интерфейс), рантайм ищет itab в глобальной хэш-таблице `itabTable` (ключ —
`inter.Type.Hash ^ typ.Hash`, начальный размер 512, рост при заполнении на 75%): сначала без блокировки, при промахе —
под `itabLock`, и только потом строит новый. Построение — слияние двух списков методов, отсортированных по имени,
за O(ni + nt). Память под itab выделяется вне управляемой кучи (`persistentalloc`), удаления из таблицы в коде
нет. Поверх этого у каждого места в коде с type assertion или type switch есть свой небольшой кэш.

Сколько стоит вызов метода через интерфейс:

- Сам вызов — загрузить `ITab`, взять адрес из `Fun[i]`, сделать косвенный переход. Это дешевле поиска в map и
  не зависит от числа методов.
- Основная цена косвенная: компилятор не знает, какая функция будет вызвана, поэтому не может её встроить
  (inline), а escape analysis вынужден считать аргументы убегающими в кучу. В цикле на миллионы итераций это
  заметно, в обработчике HTTP-запроса — нет.
- Если компилятор видит конкретный тип за интерфейсом, он заменяет вызов прямым (девиртуализация); PGO добавляет
  девиртуализацию по профилю для самых частых типов.
- Type switch и assertion на конкретный тип — сравнение указателя на тип (или `Hash`); assertion на интерфейс —
  поиск itab, но с кэшем на месте вызова.

Практический вывод тот же, что в разделе выше: интерфейс ставят на границе пакета, где нужна подмена, а не на
каждую внутреннюю функцию. Для горячих путей смотрят `go build -gcflags=-m` (что встроилось и что убежало в
кучу) и профиль (см. [Testing and Profiling](../testing-and-profiling/index.md)).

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

### Как растёт ёмкость

Когда места не хватает, `append` вызывает `runtime.growslice`, а новую ёмкость считает `nextslicecap`. Правило
(в таком виде — с Go 1.18; раньше порог был 1024 и переход от ×2 к ×1,25 был скачком):

```go
func nextslicecap(newLen, oldCap int) int {
	newcap := oldCap
	doublecap := newcap + newcap
	if newLen > doublecap {
		return newLen
	}

	const threshold = 256
	if oldCap < threshold {
		return doublecap
	}
	for {
		newcap += (newcap + 3*threshold) >> 2

		if uint(newcap) >= uint(newLen) {
			break
		}
	}

	if newcap <= 0 {
		return newLen
	}
	return newcap
}
```

- Нужно больше, чем удвоенная ёмкость (`append(s, big...)`), — берётся ровно требуемая длина.
- Ёмкость меньше 256 — удвоение.
- Иначе `newcap += (newcap + 768) / 4`: множитель плавно снижается от 2 к 1,25 (для 256 — ×2, для 4096 — ≈×1,3).
- Результат в байтах округляется вверх до size class аллокатора (`roundupsize`), поэтому фактическая ёмкость
  обычно больше расчётной. Для `[]int` после 512 формула даёт 832, это 6656 байт, ближайший size class — 6784
  байта, итоговая ёмкость — 848.

Что из этого следует:

- `append` амортизированно O(1), но каждый рост — выделение нового массива и копирование старого; старый массив
  становится мусором. Если размер известен — `make([]T, 0, n)`: одна аллокация вместо десятка.
- На точные значения `cap` после `append` опираться нельзя: спецификация их не фиксирует, формула менялась и
  зависит от size class.
- Большой slice, выросший через `append`, держит до четверти ёмкости про запас. Для долгоживущих данных лишнее
  срезают `slices.Clip` (ограничивает `cap` до `len`, не копируя) или копируют в slice точного размера.
- `slices.Grow(s, n)` резервирует место под `n` будущих элементов одним выделением.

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

### Swiss Tables

До Go 1.24 map был массивом bucket'ов по 8 пар с цепочками overflow-bucket'ов. Новая реализация — открытая
адресация по схеме Swiss Tables:

- Слоты объединены в группы по 8. У группы есть управляющее слово на 64 бита — по байту на слот: «пуст», «удалён»
  или «занят» плюс младшие 7 бит хэша ключа (`h2`).
- Старшие 57 бит хэша (`h1`) выбирают группу, с которой начинается поиск. Все 8 байт управляющего слова
  сравниваются с `h2` одной операцией, и ключи сравниваются только в совпавших слотах. Промах обычно обходится
  без единого сравнения ключей.
- Таблица допускает более высокий коэффициент заполнения, чем старые bucket'ы, — меньше памяти на тот же объём
  данных.
- Map — не одна таблица, а каталог независимых таблиц, не более 1024 записей в каждой; таблицу выбирают старшие
  биты хэша (extendible hashing). Заполненная таблица расщепляется на две, и одна вставка копирует не больше
  1024 записей — так ограничена задержка отдельной операции без инкрементального переноса, который был в старой
  реализации.
- По замерам команды Go операции с map в микробенчмарках быстрее до 60% по сравнению с 1.23, на полных
  приложениях среднее геометрическое выигрыша по CPU — около 1,5%.

Для прикладного кода семантика не изменилась: порядок обхода по-прежнему случайный, изменение map во время
`range` разрешено (удалённая запись не будет выдана, новая — может быть выдана, а может и нет), конкурентная
запись — по-прежнему fatal error. Осталось в силе и правило про предвыделение: `make(map[K]V, n)` избавляет от
промежуточных ростов. Память после массового `delete` map не возвращает: слоты помечаются свободными, но таблицы
не сжимаются — долгоживущий map, который сильно вырос и опустел, пересоздают.

## Итераторы и range-over-func

С Go 1.23 `for range` принимает функцию. Допустимы три формы: `func(yield func() bool)`,
`func(yield func(V) bool)` и `func(yield func(K, V) bool)`. Для двух последних в пакете `iter` есть имена:

```go
type Seq[V any] func(yield func(V) bool)
type Seq2[K, V any] func(yield func(K, V) bool)
```

Это push-итератор: функция сама обходит данные и на каждый элемент вызывает `yield`. Тело цикла `for range`
компилятор превращает в эту функцию `yield`; `break` и `return` в теле цикла становятся `return false` из неё.

```go
package main

import (
	"fmt"
	"iter"
	"maps"
	"slices"
)

type Order struct {
	ID    int
	Total int
}

type Orders struct{ items []Order }

func (o *Orders) All() iter.Seq2[int, Order] {
	return func(yield func(int, Order) bool) {
		for i, item := range o.items {
			if !yield(i, item) {
				return
			}
		}
	}
}

func Filter[V any](seq iter.Seq[V], keep func(V) bool) iter.Seq[V] {
	return func(yield func(V) bool) {
		for v := range seq {
			if keep(v) && !yield(v) {
				return
			}
		}
	}
}

func main() {
	orders := &Orders{items: []Order{{ID: 1, Total: 500}, {ID: 2, Total: 12000}, {ID: 3, Total: 7000}}}

	for i, o := range orders.All() {
		if o.Total > 10000 {
			fmt.Println("first big:", i, o.ID)
			break
		}
	}

	big := Filter(slices.Values(orders.items), func(o Order) bool { return o.Total >= 7000 })
	fmt.Println(slices.Collect(big))

	stock := map[string]int{"nut": 7, "bolt": 1}
	fmt.Println(slices.Sorted(maps.Keys(stock)))

	next, stop := iter.Pull(big)
	defer stop()
	first, ok := next()
	fmt.Println(first, ok)
}
```

```text
first big: 1 2
[{2 12000} {3 7000}]
[bolt nut]
{2 12000} true
```

Правила для автора итератора:

- Результат `yield` проверяют всегда. `false` означает, что цикл завершён (`break`, `return`, паника в теле), и
  итератор обязан выйти; повторный вызов `yield` после `false` — паника рантайма.
- Освобождение ресурсов (закрыть `rows`, файл) пишут через `defer` внутри итератора: он сработает и при досрочном
  выходе из цикла. Это главное удобство по сравнению с парой `Next()`/`Close()`.
- Ошибку обхода отдают вторым значением (`iter.Seq2[T, error]`) или отдельным методом `Err()` после цикла, как у
  `bufio.Scanner` и `sql.Rows`.
- Имена по соглашению из документации `iter`: основной итератор коллекции — метод `All`, остальные называют по
  тому, что обходится (`Backward`, `Keys`, `Values`).
- Итератор обычно можно обойти повторно, каждый `range` начинает заново. Одноразовый итератор (чтение потока)
  должен сказать об этом в документации.

Что есть в стандартной библиотеке (Go 1.23):

| Пакет | Функции |
| --- | --- |
| `slices` | `All`, `Values`, `Backward`, `Chunk` — получить итератор; `Collect`, `AppendSeq`, `Sorted`, `SortedFunc`, `SortedStableFunc` — собрать из итератора |
| `maps` | `All`, `Keys`, `Values` — получить итератор; `Collect`, `Insert` — собрать из итератора |

`maps.Keys` и `maps.Values` возвращают итератор, а не slice: нужен slice — `slices.Collect(maps.Keys(m))` или
сразу `slices.Sorted(...)`.

`iter.Pull` превращает push-итератор в pull-форму — пару функций `next` и `stop`:

```go
func Pull[V any](seq Seq[V]) (next func() (V, bool), stop func())
```

Она нужна, когда значения берут не подряд в одном цикле: слияние двух отсортированных последовательностей,
попарное сравнение, парсер с заглядыванием вперёд. Если последовательность не вычитана до конца, `stop` вызывать
обязательно (обычно `defer stop()`), иначе итератор останется приостановленным вместе со своими ресурсами.
Pull-форма дороже обычного `range`: исходный итератор выполняется в отдельной сопрограмме рантайма, и каждый
`next` — переключение на неё и обратно.

Когда итератор уместен: обход собственной коллекции без раскрытия её устройства, ленивые последовательности
(постраничное чтение из БД или API, где следующая страница запрашивается по мере обхода), цепочки преобразований
без промежуточных slice. Когда нет: если данные уже лежат в slice и помещаются в память — возвращают slice, его
проще отлаживать и можно обойти дважды без оговорок. Для разработчика на PHP ближайший аналог — генераторы
(`yield`), с той разницей, что в Go тело цикла вызывается из итератора как функция.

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
- [Faster Go maps with Swiss Tables](https://go.dev/blog/swisstable) — группы, управляющее слово, расщепление
  таблиц, замеры.
- [runtime/slice.go](https://github.com/golang/go/blob/master/src/runtime/slice.go) — `growslice` и `nextslicecap`.
- [internal/abi/iface.go](https://github.com/golang/go/blob/master/src/internal/abi/iface.go) и
  [runtime/iface.go](https://github.com/golang/go/blob/master/src/runtime/iface.go) — `ITab`, `itabTable`, `getitab`.
- [Go 1.23 Release Notes](https://go.dev/doc/go1.23) — range-over-func, пакет `iter`, итераторы в `slices` и `maps`.
- [Package iter](https://pkg.go.dev/iter) — `Seq`, `Seq2`, `Pull`, соглашения об именах.
- [Go 1.27 Release Notes](https://go.dev/doc/go1.27) — generic methods.
