# Interface Segregation Principle (ISP)

Клиент не зависит от методов, которые не вызывает. Интерфейс описывает потребность вызывающего, а не возможности
реализации.

## Пример

```php
interface FileStorage
{
    public function read(string $path): string;

    public function write(string $path, string $contents): void;

    public function delete(string $path): void;

    public function temporaryUrl(string $path, int $ttl): string;
}
```

Генератору счетов нужен только `write()`. Но в его тесте придётся описать четыре метода, а реализация на локальном диске
не умеет `temporaryUrl()` и бросит исключение — это уже нарушение [LSP](../liskov-substitution/index.md).

```php
interface ReadsFiles
{
    public function read(string $path): string;
}

interface WritesFiles
{
    public function write(string $path, string $contents): void;
}

final class LocalStorage implements ReadsFiles, WritesFiles
{
    /** @var array<string, string> */
    private array $files = [];

    public function read(string $path): string
    {
        return $this->files[$path] ?? throw new RuntimeException("No file {$path}");
    }

    public function write(string $path, string $contents): void
    {
        $this->files[$path] = $contents;
    }
}
```

Если нужны оба, PHP принимает пересечение: `function __construct(private ReadsFiles&WritesFiles $files)`.

## Go

Там интерфейс объявляет потребитель, и тип подходит под него без `implements`. Поэтому интерфейсы из одного-двух методов
(`io.Reader`, `io.Writer`) получаются сами собой. Рекомендации Go прямо советуют держать интерфейс в пакете, который его
использует. Подробнее — в [типах и интерфейсах Go](../../../../languages/go/types-and-interfaces/index.md).

## Когда не дробить

- Методы всегда вызывают вместе: `begin()` и `commit()` по отдельности бесполезны.
- Клиент один. Интерфейс на каждый метод ничего ему не даёт.

Делят по группам вызывающих, а не по числу методов.

## Не только интерфейсы

- Событие на 60 полей, из которых потребителю нужны три.
- Эндпоинт, который отдаёт весь заказ ради статуса.
- Пакет, который тянет десять зависимостей ради одной функции
  ([CRP](../../package-principles/index.md)).
