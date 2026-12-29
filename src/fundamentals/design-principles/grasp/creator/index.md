# Creator

Объект A создаёт тот, кто его содержит, ведёт учёт таких объектов или имеет данные для создания.

```php
final class Order
{
    /** @var list<OrderLine> */
    private array $lines = [];

    public function addLine(string $productId, int $price, int $quantity): void
    {
        $this->lines[] = new OrderLine($productId, $price, $quantity);
    }

    public function linesCount(): int
    {
        return count($this->lines);
    }
}

final readonly class OrderLine
{
    public function __construct(
        public string $productId,
        public int $price,
        public int $quantity,
    ) {
    }
}
```

Снаружи `OrderLine` не создают, поэтому добавить строку в обход правил заказа нельзя. Корень
[агрегата](../../../app-architecture/ddd/aggregates/index.md) — типичный Creator.

## Когда поручить другому

| Ситуация | Кто создаёт |
|---|---|
| Нужны внешние данные: курс, номер из последовательности | application service достаёт и передаёт |
| Вариантов класса несколько | [фабрика](../../../design-patterns/gof/creational/index.md) |
| Есть понятные способы: «черновик», «из корзины» | именованный конструктор `Order::fromCart()` |
| Объект со своими зависимостями: клиент, сервис | контейнер |

`new` для value object и сущностей — нормально. Через контейнер создают сервисы, а не данные.
