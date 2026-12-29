# Low Coupling

Из двух вариантов выбирают тот, где меньше зависимостей и они слабее. Это не цель сама по себе, а критерий для всех
остальных решений.

```php
final class Invoice
{
    public function __construct(private readonly Customer $customer)
    {
    }

    public function header(): string
    {
        return $this->customer->profile()->company()->name();
    }
}
```

Счёт зависит от трёх классов ради строки. Достаточно передать её:

```php
final readonly class Invoice
{
    public function __construct(private string $companyName)
    {
    }

    public function header(): string
    {
        return $this->companyName;
    }
}
```

Заодно решена и другая задача: счёт хранит название на момент выставления.

## Число связей — не всё

- Зависимость от `DateTimeImmutable` или `Money` безвредна: они не меняются.
- Одна зависимость от нестабильного чужого API опаснее пяти от своих value objects.
- Событие вместо вызова убирает связь из кода, но не из процесса: содержимое события остаётся контрактом.

Нулевая связанность бывает у кода, который ничего не делает вместе. Виды связей и как их ослабить — в
[связанности и связности](../../coupling-and-cohesion/index.md).
