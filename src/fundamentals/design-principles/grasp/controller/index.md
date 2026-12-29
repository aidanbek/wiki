# Controller

Первый объект за интерфейсом пользователя, который принимает системную операцию. Название сбивает: в GRASP это не
HTTP-контроллер, а сценарий за ним.

```php
final readonly class CancelOrder
{
    public function __construct(public string $orderId, public string $reason)
    {
    }
}

final readonly class CancelOrderHandler
{
    public function __construct(private OrderRepository $orders)
    {
    }

    public function handle(CancelOrder $command): void
    {
        $order = $this->orders->get($command->orderId);
        $order->cancel($command->reason);
        $this->orders->save($order);
    }
}
```

HTTP-контроллер, консольная команда и consumer разбирают свой формат и вызывают один handler.

## Кто что делает

| | HTTP-контроллер | Handler | Агрегат |
|---|---|---|---|
| Формат запроса, коды ответа | да | — | — |
| Транзакция, загрузка, сохранение | — | да | — |
| Можно ли отменить | — | — | да |

## Ошибки

- `OrderService` на сорок методов: у него сорок зависимостей и никакой связности. Один сценарий — один класс.
- Бизнес-условие в handler: второй сценарий его повторит.
- Handler вызывает handler: непонятно, где транзакция. Общее выносят в домен.
- В handler передают `Request`: из очереди его уже не вызвать.

Как это выглядит в Laravel — в [MVC](../../../design-patterns/architectural/mvc/index.md).
