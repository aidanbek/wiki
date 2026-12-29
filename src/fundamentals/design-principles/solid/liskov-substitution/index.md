# Liskov Substitution Principle (LSP)

Код, написанный для базового типа, работает с любым подтипом и не знает об этом. Подтип соблюдает не только сигнатуру, но и
поведение.

## Правила

| Что | Подтип может | Не может |
|---|---|---|
| Требования к аргументам | принять больше | потребовать больше |
| Обещания о результате | вернуть точнее | вернуть меньше обещанного |
| Исключения | бросить подтип обещанного | бросить новое, о котором вызывающий не знает |
| Инварианты | добавить свои | нарушить родительские |

## Что проверяет PHP

Язык проверяет типы: параметр можно расширить, возвращаемый тип — сузить. Обратное не скомпилируется:

```php
interface Export
{
    public function write(iterable $rows): string;
}

final class CsvExport implements Export
{
    public function write(array $rows): string
    {
        return '';
    }
}
```

```text
Fatal error: Declaration of CsvExport::write(array $rows): string must be compatible with Export::write(Traversable|array $rows): string
```

Подробности — в [современном PHP](../../../../languages/php/modern-php/index.md).

Поведение язык не проверяет. Это компилируется, но нарушает LSP:

```php
interface PriceList
{
    /** @return list<int> */
    public function prices(): array;
}

final class RemotePriceList implements PriceList
{
    public function prices(): array
    {
        throw new RuntimeException('Call load() first');
    }
}
```

## Где встречается

| Случай | Что ломается | Как исправить |
|---|---|---|
| `NotSupportedException` в методе интерфейса | вызывающий проверяет тип | [разделить интерфейс](../interface-segregation/index.md) |
| Реализация требует вызвать `init()` | подстановка не работает | готовить всё в конструкторе или фабрике |
| `null` вместо исключения | ошибка всплывает далеко | договориться в интерфейсе |
| Одна реализация идемпотентна, другая нет | дубли при повторе | записать требование в контракт и тест |
| Fake в тестах добрее настоящего | тесты зелёные, прод нет | общий контрактный тест |

`Square extends Rectangle` — классический пример: `setWidth()` меняет и высоту, хотя вызывающий этого не ждёт. Если
объекты неизменяемы, проблемы нет.

## Проверка

Один набор тестов на интерфейс, его запускают для каждой реализации. Пример — в
[Repository](../../../design-patterns/architectural/repository/index.md).

## Источники

- [PHP Manual, Covariance and Contravariance](https://www.php.net/manual/en/language.oop5.variance.php)
