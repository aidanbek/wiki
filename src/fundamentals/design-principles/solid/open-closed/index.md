# Open/Closed Principle (OCP)

Модуль открыт для расширения и закрыт для изменения: новое поведение добавляют новым кодом, не трогая работающий.

## Две трактовки

| | Бертран Мейер, 1988 | Роберт Мартин |
|---|---|---|
| Чем расширяют | наследованием от готового класса | новой реализацией интерфейса |
| Что закрыто | выпущенный класс | код, который пользуется абстракцией |
| Сегодня | редко: наследование реализации хрупко | обычный смысл термина |

## Пример

```php
interface DeliveryRate
{
    public function supports(string $method): bool;

    public function price(int $weight): int;
}

final readonly class CourierRate implements DeliveryRate
{
    public function supports(string $method): bool
    {
        return $method === 'courier';
    }

    public function price(int $weight): int
    {
        return 1500 + $weight;
    }
}

final readonly class DeliveryPrice
{
    /** @param iterable<DeliveryRate> $rates */
    public function __construct(private iterable $rates)
    {
    }

    public function for(string $method, int $weight): int
    {
        foreach ($this->rates as $rate) {
            if ($rate->supports($method)) {
                return $rate->price($weight);
            }
        }

        throw new DomainException("Unknown delivery method {$method}");
    }
}
```

Новый способ — новый класс и строка регистрации. `DeliveryPrice` не меняется.

В Laravel так устроены драйверы: `Cache::extend()`, `Auth::extend()`. Middleware и слушатели событий — тоже точки
расширения.

## Когда хватит match

```php
$price = match ($method) {
    DeliveryMethod::Courier => 1500 + $weight,
    DeliveryMethod::Pickup => 0,
};
```

- Вариантов мало, они известны, их меняет одна команда — `match` по enum читается лучше. PHPStan укажет пропущенный
  вариант.
- Реализации пишут разные команды, вариантов много или у каждого свои зависимости — интерфейс.

Есть и обратная сторона. Интерфейс упрощает новый вариант, но усложняет новую операцию: метод придётся добавить во все
реализации. `match` наоборот.

## Когда вводить

Закрыться от всех изменений нельзя, выбирают одно направление. Подсказывает его второе реальное изменение, а не первая
догадка (см. [YAGNI](../../yagni/index.md)).

## Источники

- [Robert C. Martin, The Open Closed Principle](https://blog.cleancoder.com/uncle-bob/2014/05/12/TheOpenClosedPrinciple.html)
