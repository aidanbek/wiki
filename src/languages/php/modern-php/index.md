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
