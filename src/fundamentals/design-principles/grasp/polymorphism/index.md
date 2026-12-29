# Polymorphism

Когда поведение зависит от типа, его кладут в сам тип, а не проверяют тип снаружи.

```php
interface PaymentMethod
{
    public function fee(int $amount): int;
}

final readonly class Card implements PaymentMethod
{
    public function fee(int $amount): int
    {
        return intdiv($amount * 2, 100);
    }
}

final readonly class Cash implements PaymentMethod
{
    public function fee(int $amount): int
    {
        return 0;
    }
}
```

Вместо `if ($type === 'card')` в расчёте, в чеке и в отчёте — один вызов `$method->fee($amount)`.

## Три способа в PHP

| Способ | Когда |
|---|---|
| `match` в одном месте | выбор встречается один раз |
| Метод у enum | вариантов немного, зависимостей у них нет |
| Интерфейс и классы | у вариантов свои зависимости или их добавляют другие команды |

```php
enum DeliveryMethod: string
{
    case Courier = 'courier';
    case Pickup = 'pickup';

    public function needsAddress(): bool
    {
        return $this === self::Courier;
    }
}
```

Повод перейти от `match` к интерфейсу — тот же набор вариантов во втором и третьем месте.

Где-то выбор всё равно останется: строку из базы или запроса надо превратить в объект. Это место должно быть одно, на
границе.

Компромисс между новым вариантом и новой операцией — в [OCP](../../solid/open-closed/index.md).
