# Single Responsibility Principle (SRP)

У модуля одна причина для изменения. Мартин уточняет, что такое причина: это люди, которые просят изменить. Модуль отвечает
перед одной группой заказчиков (actor).

«Класс делает одну вещь» — другое правило, и к SRP оно не относится.

## Нарушение

```php
final class SellerPayout
{
    public function amount(): int
    {
        return $this->billableTotal();
    }

    public function reportRow(): string
    {
        return "seller;{$this->billableTotal()}";
    }

    private function billableTotal(): int
    {
        return 1000;
    }
}
```

Сумму к выплате задаёт бухгалтерия, строку отчёта — отдел по работе с продавцами. Второй отдел просит учесть в отчёте
возвраты, разработчик правит общий `billableTotal()`, и меняются выплаты. Оба метода короткие и связаны одной темой, а
хозяева у них разные.

Решение — два класса, каждый со своим расчётом. Совпадающий код здесь
[случайный](../../dry/index.md): совпал сегодня, разойдётся завтра.

## Как найти

- Спросить, кто придёт с требованием изменить метод. Два разных отдела — два модуля.
- Посмотреть, из каких задач в трекере меняли файл.
- Заметить конфликты слияния: две команды правят один класс по разным поводам.

## Перегиб

`UserValidator`, `UserCreator`, `UserUpdater`, `UserNotifier` по одному методу — не SRP. Если их меняют по одной причине и
всегда вместе, разделение только мешает читать.

## См. также

- [High Cohesion](../../grasp/high-cohesion/index.md) — мера того, насколько связано содержимое.
- [Принципы пакетов](../../package-principles/index.md) — CCP, то же для пакетов.

## Источники

- [Robert C. Martin, The Single Responsibility Principle](https://blog.cleancoder.com/uncle-bob/2014/05/08/SingleReponsibilityPrinciple.html)
