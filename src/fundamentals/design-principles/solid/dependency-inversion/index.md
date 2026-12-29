# Dependency Inversion Principle (DIP)

Бизнес-правила не зависят от технических деталей. Обе стороны зависят от абстракции, и принадлежит она той стороне, где
правила.

## Кому принадлежит интерфейс

Это главный вопрос принципа. Само слово `interface` ничего не инвертирует:

| Где интерфейс | Куда смотрит зависимость | Это DIP |
|---|---|---|
| рядом с реализацией: `Infrastructure\SmsClientInterface` | домен → инфраструктура | нет |
| у потребителя: `Ordering\Domain\OrderNotifier` | инфраструктура → домен | да |

Проверка: удалить каталог `Infrastructure`. Если домен всё ещё проходит статический анализ, зависимость развёрнута.

## Пример

```php
namespace Shop\Ordering\Application;

interface OrderNotifier
{
    public function orderIsReady(string $orderId): void;
}
```

```php
namespace Shop\Ordering\Infrastructure;

use Shop\Ordering\Application\OrderNotifier;

final readonly class SmsOrderNotifier implements OrderNotifier
{
    public function __construct(private SmsGateway $gateway)
    {
    }

    public function orderIsReady(string $orderId): void
    {
        $this->gateway->send("Заказ {$orderId} готов");
    }
}
```

Интерфейс назван потребностью, а не технологией. `sendSms(string $phone, string $text)` оставил бы в сценарии знание о
канале, и замена на push потребовала бы его переписать.

## Что с чем путают

| Термин | О чём |
|---|---|
| DIP | куда направлена зависимость в исходном коде |
| [DI](../../../design-patterns/dependency-management/dependency-injection/index.md) | объект получает зависимости снаружи |
| [IoC](../../../design-patterns/dependency-management/inversion-of-control/index.md) | кто вызывает: фреймворк твой код или наоборот |

Можно внедрять через конструктор конкретный класс: DI есть, DIP нет.

## Когда не нужен

- Стабильные вещи: `DateTimeImmutable`, коллекции, `Money`. Инвертируют то, что изменчиво.
- Одна реализация, замены не будет, в тестах подходит настоящая. Интерфейс добавят, когда понадобится.
- Внутри инфраструктуры: репозиторию на PostgreSQL незачем скрывать от себя PostgreSQL.

Направление проверяет [Deptrac](../../../app-architecture/layered-clean-onion/index.md).
