# Pure Fabrication

Класс, которого нет в предметной области. Его придумывают, когда [эксперт](../information-expert/index.md) по данным
получил бы чужую обязанность.

| Класс | Что снимает с предметных объектов |
|---|---|
| `OrderRepository` | сохранение |
| `InvoicePdf` | формат |
| `OutboxPublisher` | доставку |
| `ImportOffers` | порядок шагов |

## Доменный сервис — отдельный случай

```php
final readonly class ReserveAllocation
{
    /**
     * @param array<string, int> $stockByWarehouse
     *
     * @return array<string, int>
     */
    public function allocate(int $quantity, array $stockByWarehouse): array
    {
        arsort($stockByWarehouse);

        $result = [];
        foreach ($stockByWarehouse as $warehouse => $available) {
            if ($quantity === 0) {
                break;
            }
            $taken = min($available, $quantity);
            if ($taken > 0) {
                $result[$warehouse] = $taken;
                $quantity -= $taken;
            }
        }

        return $quantity === 0 ? $result : throw new DomainException('Not enough stock');
    }
}
```

Распределить резерв по складам не может ни один склад: он видит только себя. Класса с таким именем в бизнесе нет, но
операцию эксперт узнает. Поэтому такой сервис лежит в домене, а `InvoicePdf` — в инфраструктуре.

## Опасность

Придумать класс проще, чем найти владельца. Если под каждый глагол заведён `Calculator`, `Checker` и `Processor`, у
предметных объектов остались одни геттеры.

Порядок такой: сначала эксперт, и только если он ухудшает связность — новый класс.
