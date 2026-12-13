# Modern PHP: возможности 8.0–8.6

Что появилось в языке с 8.0 по 8.6, с минимальными рабочими примерами, и что объявлено deprecated. Справка по
версиям на декабрь 2026 (php.net):

| Ветка | Релиз | Активная поддержка до | Security до |
| --- | --- | --- | --- |
| 8.2 | 08.12.2022 | 31.12.2024 | 31.12.2026 |
| 8.3 | 23.11.2023 | 31.12.2025 | 31.12.2027 |
| 8.4 | 21.11.2024 | 31.12.2026 | 31.12.2028 |
| 8.5 | 20.11.2025 | 31.12.2027 | 31.12.2029 |
| 8.6 | 19.11.2026 | 31.12.2028 | 31.12.2030 |

Все примеры предполагают `declare(strict_types=1);` в начале файла.

## 8.0: named arguments, promotion, match, nullsafe

Constructor promotion объявляет свойство прямо в сигнатуре конструктора. Named arguments позволяют пропускать
параметры со значениями по умолчанию и делают вызов самодокументируемым.

```php
final class Money
{
    public function __construct(
        public readonly int $amount,
        public readonly string $currency = 'KZT',
    ) {}
}

$price = new Money(amount: 1500);
$json = json_encode(['a' => 1], flags: JSON_THROW_ON_ERROR);
```

Имя параметра становится частью публичного контракта: переименование ломает вызывающих. Фреймворки это
оговаривают — например, Laravel не включает имена параметров в гарантии обратной совместимости.

`match` — выражение со строгим сравнением (`===`), без проваливания и с `UnhandledMatchError`, если ни одна ветка
не подошла. Форма `match (true)` заменяет цепочку `if`/`elseif`.

```php
function shippingCost(int $weightGrams): int
{
    return match (true) {
        $weightGrams <= 500 => 800,
        $weightGrams <= 2000 => 1500,
        default => 3000,
    };
}

function label(int $status): string
{
    return match ($status) {
        200, 201 => 'ok',
        404 => 'not found',
    };
}
```

`label(500)` бросит `UnhandledMatchError` — это полезное свойство: забытый случай виден сразу, а не превращается
в `null`.

Nullsafe-оператор обрывает цепочку на первом `null`: `$order?->customer?->address?->city`. В той же версии —
union types (`int|string`), `mixed`, `static` как тип возврата, атрибуты `#[...]`, `throw` как выражение,
`str_contains()`, `str_starts_with()`, `str_ends_with()`.

## 8.1: enum, readonly, first-class callable, fibers

Enum — отдельный вид типа с конечным набором значений. Backed enum хранит скалярное значение и умеет
`from()` (исключение на неизвестном значении) и `tryFrom()` (вернёт `null`). У enum могут быть методы,
константы и интерфейсы, но не состояние.

```php
enum OrderStatus: string
{
    case New = 'new';
    case Paid = 'paid';
    case Cancelled = 'cancelled';

    public function isFinal(): bool
    {
        return $this === self::Cancelled;
    }

    public function canTransitionTo(self $next): bool
    {
        return match ($this) {
            self::New => in_array($next, [self::Paid, self::Cancelled], true),
            self::Paid => $next === self::Cancelled,
            self::Cancelled => false,
        };
    }
}

$status = OrderStatus::from('new');
$unknown = OrderStatus::tryFrom('archived');
$all = array_column(OrderStatus::cases(), 'value');
```

`match` по enum без `default` даёт проверку полноты: статический анализатор сообщит о необработанном case,
когда в enum добавят новый.

`readonly`-свойство инициализируется один раз и только изнутри класса. Readonly запрещает переприсваивание
свойства, но не делает неизменяемым объект, на который оно ссылается.

First-class callable `foo(...)` создаёт `Closure` из любой вызываемой сущности и сохраняет типы — в отличие от
строк и массивов-callable, его понимают IDE и статический анализ.

```php
final class PriceFormatter
{
    public function format(int $amount): string
    {
        return number_format($amount, 0, '.', ' ') . ' ₸';
    }
}

$format = (new PriceFormatter())->format(...);
$labels = array_map($format, [1500, 249990]);
$lengths = array_map(strlen(...), ['a', 'bb']);
```

Fiber — прерываемая функция со своим стеком: `Fiber::suspend()` отдаёт управление наружу из любой глубины
вызовов, `resume()` возвращает его обратно. Это кооперативная многозадачность в одном потоке, а не
параллелизм.

```php
$fiber = new Fiber(function (string $first): string {
    $second = Fiber::suspend("got {$first}");

    return "got {$second}";
});

$a = $fiber->start('one');
$fiber->resume('two');
$b = $fiber->getReturn();
```

Здесь `$a === 'got one'`, `$b === 'got two'`. В прикладном коде fibers напрямую почти не используют: это
строительный блок для библиотек с event loop (Revolt, AMPHP, ReactPHP), которые прячут за ними неблокирующий
ввод-вывод. Сами по себе fibers не делают блокирующий `PDO` или `curl_exec()` асинхронным.

Ещё в 8.1: `new` в значениях по умолчанию параметров, pure intersection types (`Countable&Traversable`), тип
`never`, `final` для констант класса, `array_is_list()`.

## 8.2: readonly-классы и DNF-типы

`readonly class` делает readonly все свойства и запрещает динамические. DNF-типы разрешают объединять
пересечения: каждая группа пересечений берётся в скобки.

```php
interface HasId
{
    public function id(): int;
}

interface HasName
{
    public function name(): string;
}

final readonly class Point
{
    public function __construct(
        public float $lat,
        public float $lon,
    ) {}
}

function describe((HasId&HasName)|null $entity): string
{
    return $entity === null ? 'none' : "{$entity->id()}: {$entity->name()}";
}
```

Также: `null`, `false`, `true` как самостоятельные типы, константы в трейтах, расширение Random
(`Random\Randomizer`), атрибут `#[\SensitiveParameter]`, скрывающий значение параметра в стек-трейсах.

## 8.3: типизированные константы и `#[\Override]`

```php
interface HasVersion
{
    const string VERSION = '1.0';
}

abstract class Handler
{
    abstract public function handle(string $payload): void;
}

final class LoggingHandler extends Handler
{
    #[\Override]
    public function handle(string $payload): void
    {
        error_log($payload);
    }
}

$name = 'VERSION';
$version = HasVersion::{$name};
$valid = json_validate('{"a": 1}');
```

`#[\Override]` превращает опечатку в имени метода или удаление метода у родителя в ошибку компиляции. Типизированная
константа не даёт потомку подменить тип значения. `json_validate()` проверяет JSON без построения структуры в
памяти.

## 8.4: property hooks, asymmetric visibility

Property hooks навешивают логику на чтение и запись свойства без геттеров и сеттеров. Свойство только с `get`,
не обращающимся к самому себе, — виртуальное: оно не хранит значение.

```php
final class User
{
    public string $email {
        set(string $value) {
            if (! filter_var($value, FILTER_VALIDATE_EMAIL)) {
                throw new InvalidArgumentException('Invalid email');
            }

            $this->email = strtolower($value);
        }
    }

    public string $fullName {
        get => "{$this->firstName} {$this->lastName}";
    }

    public function __construct(
        public string $firstName,
        public string $lastName,
        string $email,
    ) {
        $this->email = $email;
    }
}

$user = new User('Ada', 'Lovelace', 'Ada@Example.com');
```

После этого `$user->email === 'ada@example.com'`, `$user->fullName === 'Ada Lovelace'`. Хуки можно объявлять в
интерфейсах (`public string $name { get; }`), что позволяет описывать контракт через свойства.

Asymmetric visibility разводит видимость чтения и записи. В отличие от `readonly`, свойство можно менять
сколько угодно раз, но только изнутри.

```php
final class Counter
{
    public private(set) int $value = 0;

    public function increment(): void
    {
        $this->value++;
    }
}

$counter = new Counter();
$counter->increment();
$current = $counter->value;
```

Присваивание `$counter->value = 10` снаружи даст `Error`.

Ещё в 8.4: `new Foo()->method()` без скобок вокруг `new`, функции `array_find()`, `array_find_key()`,
`array_any()`, `array_all()`, атрибут `#[\Deprecated]` для своего кода, lazy objects (отложенная инициализация
объекта через Reflection — основа прокси в ORM и контейнерах), `PDO::connect()` с драйверными подклассами.

### Lazy objects

Lazy object — экземпляр обычного класса, инициализация которого отложена до первого обращения к состоянию. До
8.4 то же делали сгенерированные классы-прокси (Doctrine, Symfony, ocramius/proxy-manager); теперь это умеет сам
движок, без генерации кода и без наследования, поэтому работает и с `final`-классами. Создаются они только через
Reflection, двумя стратегиями:

| | Ghost — `newLazyGhost()` | Proxy — `newLazyProxy()` |
| --- | --- | --- |
| Что делает инициализатор | Заполняет сам объект на месте, ничего не возвращает | Возвращает готовый настоящий экземпляр |
| После инициализации | Обычный объект, неотличим от созданного через `new` | Прокси остаётся и пересылает обращения к свойствам настоящему экземпляру |
| Идентичность | Одна | Две: прокси и настоящий объект — разные экземпляры |
| Когда брать | Создание и инициализацию контролируешь сам: сущность ORM, DTO из хранилища | Экземпляр создаёт кто-то другой: фабрика, контейнер |

```php
final class Product
{
    public function __construct(
        public int $id,
        public string $title,
        public int $priceCents,
    ) {
    }

    public function label(): string
    {
        return "#{$this->id}";
    }
}

final class ProductRepository
{
    public int $queries = 0;

    public function reference(int $id): Product
    {
        $reflector = new ReflectionClass(Product::class);

        $product = $reflector->newLazyGhost(function (Product $product) use ($id): void {
            $this->queries++;
            $row = ['title' => 'Brake pad', 'price_cents' => 12_500];
            $product->__construct($id, $row['title'], $row['price_cents']);
        });

        $reflector->getProperty('id')->setRawValueWithoutLazyInitialization($product, $id);

        return $product;
    }
}

$repository = new ProductRepository();
$product = $repository->reference(42);

$label = $product->label();
$queriesBefore = $repository->queries;

$title = $product->title;
$queriesAfter = $repository->queries;
```

На PHP 8.5: `$label === '#42'` и `$queriesBefore === 0` — свойство `id` выставлено заранее и чтение его
инициализацию не запускает; обращение к `title` вызывает инициализатор, `$queriesAfter === 1`.
`$product instanceof Product` истинно с самого начала. В настоящем репозитории на месте массива `$row` стоит
запрос к хранилищу.

- Инициализацию запускают чтение и запись свойства, `isset()`/`unset()` на нём, `foreach` по объекту,
  `clone`, `serialize()`, `json_encode()`, `get_object_vars()`. Не запускают: вызов метода, который не трогает
  состояние, `var_dump()`, приведение к массиву, `instanceof`, сравнение идентичности.
- Если инициализатор бросил исключение, объект остаётся ленивым и попробует снова при следующем обращении;
  побочные эффекты на другие объекты не откатываются.
- Поддерживаются пользовательские классы и `stdClass`; остальные встроенные классы — нет.
- Ghost с `readonly`-свойством, выставленным заранее через `setRawValueWithoutLazyInitialization()`, нельзя
  инициализировать вызовом конструктора, который пишет в это же свойство: будет `Cannot modify readonly
  property`. Такие свойства инициализатор пропускает.
- У прокси сравнение `===` с настоящим экземпляром ложно, а `spl_object_id()` разные — это ломает код, который
  кладёт объекты в `SplObjectStorage` или `WeakMap` до и после инициализации.
- `ReflectionClass::isUninitializedLazyObject()` показывает, ленив ли объект; `initializeLazyObject()` запускает
  инициализацию явно; `resetAsLazyGhost()`/`resetAsLazyProxy()` делают ленивым существующий экземпляр.

Где это встречается на практике: ленивые сервисы в контейнерах (Symfony — атрибут `#[Lazy]` и
`#[Autowire(lazy: true)]`), ссылки на сущности в Doctrine ORM. В Eloquent отложенная загрузка связей устроена
иначе — через `__get` модели, и защищаются от неё `Model::preventLazyLoading()` (см.
[Eloquent](../laravel/eloquent/index.md) и
[Lazy Loading](../../../fundamentals/performance/resource-optimization/lazy-loading/index.md)). В прикладном коде
писать `newLazyGhost()` приходится редко: это инструмент для авторов ORM, контейнеров и сериализаторов. Цена та
же, что у любой ленивой загрузки: запрос уходит в момент первого обращения, в цикле это N+1.

## 8.5: pipe operator, clone with, `#[\NoDiscard]`

Оператор `|>` передаёт значение слева как единственный аргумент вызываемому справа. Стрелочную функцию в
цепочке нужно брать в скобки.

```php
$slug = ' PHP 8.5 Released '
    |> trim(...)
    |> (fn (string $s): string => str_replace(' ', '-', $s))
    |> (fn (string $s): string => str_replace('.', '', $s))
    |> strtolower(...);
```

Результат — `php-85-released`. Ограничение: справа нужен callable от одного аргумента, поэтому функции с
несколькими параметрами приходится оборачивать (до 8.6, см. ниже).

`clone()` принимает массив изменяемых свойств — это закрывает паттерн «with-методов» для readonly-классов.

```php
final readonly class Color
{
    public function __construct(
        public int $red,
        public int $green,
        public int $blue,
        public int $alpha = 255,
    ) {}

    public function withAlpha(int $alpha): self
    {
        return clone($this, ['alpha' => $alpha]);
    }
}

$transparent = (new Color(79, 91, 147))->withAlpha(128);
```

`#[\NoDiscard]` выдаёт предупреждение, если возвращаемое значение не использовано; `(void)` явно его отбрасывает.
Полезно для иммутабельных API, где забытый результат — всегда ошибка.

```php
#[\NoDiscard]
function withTimeout(array $options, int $seconds): array
{
    return [...$options, 'timeout' => $seconds];
}

$options = withTimeout([], 5);
(void) withTimeout($options, 10);
```

Также в 8.5: `array_first()` и `array_last()`, расширение URI (`Uri\Rfc3986\Uri`, `Uri\WhatWg\Url`) вместо
`parse_url()`, замыкания и first-class callable в константных выражениях (в том числе в аргументах атрибутов),
`final` для promoted-свойств, asymmetric visibility для статических свойств, backtrace у фатальных ошибок.

## 8.6: partial function application

Вышла 19.11.2026. Partial function application фиксирует часть аргументов и возвращает `Closure` от оставшихся:
`?` — место одного аргумента, `...` — всех остальных. Вместе с `|>` это убирает обёртки из стрелочных функций.

```php
$versions = ['8.4', '8.5', '8.6', '8.7'];
$supported = array_filter($versions, version_compare(?, '8.6', '>='));

$slug = ' PHP 8.6 Released '
    |> trim(...)
    |> str_replace(' ', '-', ?)
    |> strtolower(...);

$percent = clamp(110, 0, 100);
```

Остальное по анонсу релиза:

- `clamp($value, $min, $max)` — ограничение значения диапазоном; работает с любыми сравнимыми значениями.
- `Time\Duration` — длительность с наносекундной точностью, не привязанная к дате и часовому поясу
  (`Duration::fromSeconds(30)`, `fromMilliseconds()`, `add()`, `multiplyBy()`); подходит для таймаутов и backoff.
- Enum `SortDirection` (`Ascending`, `Descending`) как общий тип для библиотек.
- Значения по умолчанию у readonly-свойств: `public string $parser = SlugParser::class;` в readonly-классе.
- `Io\Poll` — опрос множества потоков через epoll/kqueue, фундамент для event loop вместо `stream_select()`.
- Режим исключений для ошибок потоков: `StreamErrorMode::Exception` в контексте и `StreamException` вместо
  предупреждений у `file_get_contents()` и подобных.
- `#[\Override]` для констант класса и case-ов enum; DocComment у параметров функций.
- Сессии безопаснее по умолчанию: включены `session.use_strict_mode` и `session.cookie_httponly`,
  `session.cookie_samesite=Lax`.

## Вариантность типов и LSP

[Принцип подстановки Лисков](../../../fundamentals/design-principles/solid/liskov-substitution/index.md) требует,
чтобы подтип можно было подставить вместо базового типа. Часть этого контракта — сигнатуры методов — PHP проверяет
сам при объявлении класса. Полная вариантность работает с PHP 7.4 (в 7.2 разрешили только убирать тип параметра
в потомке):

| Позиция | Правило | Что можно в потомке |
| --- | --- | --- |
| Возвращаемый тип | Ковариантен | Сузить: `Money` → `Tenge`, `?Foo` → `Foo`, `A\|B` → `A`, `iterable` → `array`, `self` → `static` |
| Тип параметра | Контравариантен | Расширить: `OrderPaid` → `Event`, `int` → `int\|string`, `Foo` → `?Foo`, убрать тип |
| Свойство | Инвариантно | Тип менять нельзя: свойство и читают, и пишут |
| Свойство только с `get` (8.4) | Ковариантно | Сузить тип; только с `set` — расширить |

Логика одна: вызывающий код знает только базовый тип. Он передаст то, что разрешал базовый метод, — значит,
потомок обязан принимать не меньше; он ждёт результат базового типа — значит, потомок обязан вернуть не больше.

```php
interface Money
{
}

final class Tenge implements Money
{
}

interface Event
{
}

final class OrderPaid implements Event
{
}

interface PriceSource
{
    public function priceFor(int $productId): Money;
}

final class TengePriceSource implements PriceSource
{
    public function priceFor(int|string $productId): Tenge
    {
        return new Tenge();
    }
}

abstract class Handler
{
    abstract public function handle(OrderPaid $event): void;
}

final class AuditHandler extends Handler
{
    public function handle(Event $event): void
    {
    }
}
```

Этот код объявляется без ошибок. Обратное — сузить параметр — движок не пропустит:

```php
interface Listener
{
    public function handle(Event $event): void;
}

final class PaidListener implements Listener
{
    public function handle(OrderPaid $event): void
    {
    }
}
```

```text
Fatal error: Declaration of PaidListener::handle(OrderPaid $event): void must be compatible with
Listener::handle(Event $event): void
```

Это самая частая форма нарушения в прикладном коде: общий интерфейс `Listener`/`Handler` с параметром базового
типа и реализации, каждая из которых умеет работать только со своим событием. Варианты: generic-интерфейс в PHPDoc
(`@template T of Event`, `@param T $event` — проверяет PHPStan, см.
[Static Analysis](../static-analysis/index.md)) или отказ от общего метода в пользу диспетчеризации по типу
параметра, как делает Laravel для слушателей.

Что язык не проверяет, хотя LSP этого требует:

- Конструкторы исключены из проверки совместимости: потомок может объявить `__construct` с любой сигнатурой.
  Поэтому `new static(...)` в родителе небезопасен, если класс не `final`; PHPStan сообщает об этом отдельно.
- Приватные методы тоже не проверяются — они не часть контракта.
- Исключения: потомок может бросать то, чего не обещал базовый тип. Пред- и постусловия, инварианты и диапазоны
  значений (`Square extends Rectangle`) в сигнатуре не выражаются вовсе.
- Имена параметров: потомок может переименовать параметр, и вызов с именованным аргументом через базовый тип
  упадёт с `Unknown named parameter`. Переименование параметра в публичном методе — несовместимое изменение.
- Типы в PHPDoc (`array<int, Order>`, generics, `non-empty-string`) движок не видит; их вариантность проверяет
  только статический анализ.

В Go этой темы почти нет: наследования нет, интерфейс реализуется неявно, и сигнатура метода должна совпадать с
интерфейсной точно (см. [Types and Interfaces](../../go/types-and-interfaces/index.md)).

## Deprecated: что чистить заранее

Deprecation в PHP — это предупреждение сейчас и ошибка в следующей мажорной версии. Список того, что чаще
встречается в прикладном коде:

| С версии | Что объявлено deprecated |
| --- | --- |
| 8.1 | `null` в не-nullable параметр встроенной функции (`strlen(null)`); интерфейс `Serializable`; неявное float → int с потерей точности |
| 8.2 | Динамические свойства (нужен `#[\AllowDynamicProperties]` или объявление свойства); интерполяция `"${var}"`; `utf8_encode()`/`utf8_decode()` |
| 8.3 | `get_class()` и `get_parent_class()` без аргументов; INI-настройки `assert.*` |
| 8.4 | Неявно nullable параметры (`function f(Foo $x = null)` → `?Foo $x = null`); `E_STRICT`; `E_USER_ERROR` в `trigger_error()` |
| 8.5 | Обратные кавычки как `shell_exec()`; приведения `(integer)`, `(boolean)`, `(double)`, `(binary)`; `null` как ключ массива; `__sleep()`/`__wakeup()` (soft) |
| 8.6 | `return` внутри `finally`; возврат значения из `__construct()`; `spl_object_hash()` (вместо него `spl_object_id()`); `is_double()`, `is_long()`, `is_integer()`, `doubleval()`; функции `mb_ereg*()` и `mb_split()` |

Несовместимые изменения 8.6, которые не дают предупреждения, а молча меняют поведение: `trim()`, `ltrim()`,
`rtrim()` по умолчанию срезают и `\f`; `fclose()`, `file_put_contents()`, `copy()` возвращают `false`, если не
удался сброс или закрытие потока; многие функции бросают `ValueError` на значения вне диапазона вместо
усечения.

Практика обновления: включить `E_ALL` на тестовом окружении, собрать deprecation-сообщения из логов и прогона
тестов, массовые правки отдать [Rector](../static-analysis/index.md) (`withPhpSets()`), новую версию сначала
поставить в CI матрицей рядом со старой.

## См. также

- [Система типов](../basics/type-system.md) — базовые типы и приведения.
- [OOP](../oop/index.md) — объектная модель.
- [Static Analysis](../static-analysis/index.md) — PHPStan, Rector, форматтеры.
- [Runtime](../runtime/index.md) — FPM, OPcache, JIT, долгоживущие процессы.

## Источники

- [PHP: Supported Versions](https://www.php.net/supported-versions.php)
- [PHP 8.0 Released](https://www.php.net/releases/8.0/en.php)
- [PHP 8.1 Released](https://www.php.net/releases/8.1/en.php)
- [PHP 8.2 Released](https://www.php.net/releases/8.2/en.php)
- [PHP 8.3 Released](https://www.php.net/releases/8.3/en.php)
- [PHP 8.4 Released](https://www.php.net/releases/8.4/en.php)
- [PHP 8.5 Released](https://www.php.net/releases/8.5/en.php)
- [PHP 8.6 Released](https://www.php.net/releases/8.6/en.php)
- [PHP Manual: Lazy Objects](https://www.php.net/manual/en/language.oop5.lazy-objects.php)
- [PHP Manual: Covariance and Contravariance](https://www.php.net/manual/en/language.oop5.variance.php)
