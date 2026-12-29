# Repository

Объект, который выглядит как коллекция агрегатов и прячет, где они лежат. Сценарий просит заказ и отдаёт его обратно, а
SQL знает только репозиторий.

## Интерфейс

```php
interface CartRepository
{
    public function get(string $id): Cart;

    public function save(Cart $cart): void;
}
```

- Лежит в домене, реализация — в инфраструктуре.
- Один на корень [агрегата](../../../app-architecture/ddd/aggregates/index.md). Для строк заказа своего нет.
- Возвращает агрегат целиком и доменное исключение, если его нет.
- Методы названы по смыслу: `findExpired(DateTimeImmutable $now)`, а не `findBy(array $criteria)`.
- Не возвращает `Builder`: вызывающий допишет условие, и SQL снова окажется в сценарии.

## Как коллекция или как хранилище

| | Collection-oriented | Persistence-oriented |
|---|---|---|
| Методы | `add()`, `get()`, `remove()` | `get()`, `save()`, `remove()` |
| Изменил агрегат | сохранится само в конце операции | нужно вызвать `save()` |
| Что требуется | [Unit of Work](../application-patterns/index.md), который следит за изменениями | ничего |
| В PHP | Doctrine | Eloquent, прямой SQL |

С Eloquent подходит второй вариант. `save()` в интерфейсе честно говорит, что без него изменения пропадут.

## Реализация

```php
final readonly class EloquentCartRepository implements CartRepository
{
    public function get(string $id): Cart
    {
        $record = CartRecord::query()->find($id) ?? throw new CartNotFound($id);

        return new Cart($record->id, $record->items);
    }

    public function save(Cart $cart): void
    {
        CartRecord::query()->updateOrCreate(['id' => $cart->id], ['items' => $cart->items()]);
    }
}
```

Две параллельные операции здесь затрут друг друга. Блокировка и версия агрегата — в
[тактическом DDD](../../../app-architecture/ddd/tactical-in-practice/index.md).

## Один тест на все реализации

Для быстрых тестов держат реализацию в памяти. Она обязана вести себя как настоящая, иначе тесты врут:

```php
final class InMemoryCartRepository implements CartRepository
{
    /** @var array<string, Cart> */
    private array $carts = [];

    public function get(string $id): Cart
    {
        return isset($this->carts[$id]) ? clone $this->carts[$id] : throw new CartNotFound($id);
    }

    public function save(Cart $cart): void
    {
        $this->carts[$cart->id] = clone $cart;
    }
}
```

```php
public static function repositories(): iterable
{
    yield 'memory' => [fn () => new InMemoryCartRepository()];
    yield 'eloquent' => [fn () => new EloquentCartRepository()];
}

#[DataProvider('repositories')]
public function test_changes_are_visible_only_after_save(Closure $make): void
{
    $repository = $make();
    $repository->save(new Cart('c1'));

    $cart = $repository->get('c1');
    $cart->add(2);
    $this->assertSame(0, $repository->get('c1')->items());

    $repository->save($cart);
    $this->assertSame(2, $repository->get('c1')->items());
}
```

Без `clone` версия в памяти отдаёт тот же объект, изменения видны без `save()`, и забытый вызов тест не заметит. `clone`
поверхностный: если внутри агрегата изменяемые объекты, нужен `__clone()`.

## Чтение списков

Списки, фильтры и отчёты — не работа репозитория: собирать агрегаты ради таблицы на экране дорого. Для них пишут
отдельный query-класс, который возвращает DTO:

```php
interface OrderListQuery
{
    /** @return list<OrderListItem> */
    public function forSeller(string $sellerId, int $limit, ?string $cursor): array;
}
```

Это первый уровень [CQRS](../../../app-architecture/cqrs/index.md).

## Нужен ли он поверх Eloquent

| Нужен | Не нужен |
|---|---|
| доменная модель отделена от таблиц | модель Eloquent и есть предметный объект |
| агрегат собирается из нескольких таблиц | одна таблица, `find()` и `save()` |
| сохранение включает версию, outbox | простой CRUD |
| одну выборку повторяют в пяти местах | хватит scope |

Обёртка с методами `all()`, `find()`, `create()`, `update()` повторяет Eloquent и возвращает его же модели. От смены базы
она не защитит: вызывающий всё равно пользуется связями и `save()`.

## Проверка примеров

Контрактный тест проходит для обеих реализаций на Laravel 13.49 и PostgreSQL 17.

## Источники

- [Martin Fowler, Repository](https://martinfowler.com/eaaCatalog/repository.html)
- [Eric Evans, Domain-Driven Design Reference (2015)](https://www.domainlanguage.com/wp-content/uploads/2016/05/DDD_Reference_2015-03.pdf)
- Деление на collection-oriented и persistence-oriented — из книги Вернона «Implementing Domain-Driven Design», по памяти.
