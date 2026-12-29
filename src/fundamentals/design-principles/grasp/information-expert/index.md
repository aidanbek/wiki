# Information Expert

Обязанность получает тот, у кого есть данные для её выполнения. С этого вопроса начинают.

```php
final class Order
{
    /** @param list<array{price: int, quantity: int}> $lines */
    public function __construct(private array $lines)
    {
    }

    public function total(): int
    {
        return array_sum(array_map(
            static fn (array $line): int => $line['price'] * $line['quantity'],
            $this->lines,
        ));
    }
}
```

Если сумму считает `OrderManager`, ему нужны все строки наружу. Потом её посчитает ещё и отчёт — уже иначе.

## Когда эксперт не подходит

У `Order` есть все данные, чтобы сохранить себя, напечатать счёт и отправить письмо. По правилу всё это его. Но класс
начнёт зависеть от базы, PDF и почты, а менять его будут по четырём причинам.

| Обязанность | Кому |
|---|---|
| Правило по своим данным | самому объекту |
| Правило по нескольким агрегатам | доменному сервису |
| Сохранение, формат, отправка | [Pure Fabrication](../pure-fabrication/index.md) |

Эксперт отвечает за решения, а не за всё, что можно сделать с его данными.

Обратная крайность — объекты только с данными и вся логика в сервисах. Фаулер называет это
[анемичной моделью](https://martinfowler.com/bliki/AnemicDomainModel.html).
