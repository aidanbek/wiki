# Тестовые данные

Подготовка данных — самая объёмная часть интеграционного теста и главный источник его хрупкости. От неё зависит,
читается ли тест (видно ли, какие данные существенны), живёт ли он при изменении схемы и не мешает ли соседям.
Страница — про способы подготовки: фабрики Eloquent, builder и object mother для доменных объектов, файловые
фикстуры, справочники, данные для стендов и нагрузочных прогонов. Изоляция данных между тестами (транзакция,
truncate, шаблонная база) разобрана в [Integration Testing](../integration-testing/index.md).

Сверено с документацией Laravel 13 (Eloquent Factories, Database Testing) (декабрь 2026). Код на странице не
запускался.

## Способы и область применения

| Способ | Что это | Где уместен | Чем плох |
| --- | --- | --- | --- |
| Литералы в тесте | Объект собран прямо в тесте | Value objects, чистые функции | Для сущности с десятью полями тест тонет в подготовке |
| Фабрика Eloquent | Значения по умолчанию плюс именованные состояния | Тесты с БД в Laravel | Легко создать невалидное с точки зрения домена состояние |
| Builder | Объект с методами `with…()` и `build()` | Агрегаты и DTO без Eloquent | Ещё один класс на поддержку |
| Object mother | Набор статических методов «типовых персонажей» | Повторяющиеся сценарии: «оплаченный заказ с доставкой» | Разрастается, когда каждому тесту нужна своя вариация |
| Файловая фикстура | JSON, XML, CSV на диске | Ответы внешних API, тела сообщений шины, прайс-листы | Устаревает молча, если не сверяется с источником |
| Сидер | Заливка при создании базы | Справочники, которые тесты только читают | Общие изменяемые данные связывают тесты между собой |
| Обезличенный слепок прода | Дамп с замаскированными персональными данными | Стенды, нагрузка, проверка миграций на объёме | Дорог в обновлении; риск утечки при плохой маскировке |
| Генерация | Случайные или объёмные данные | [Property-based](../property-based/index.md), планы запросов, нагрузка | Нужен seed и контроль распределения |

## Принципы

- **Тест создаёт свои данные сам.** Данные, пришедшие «откуда-то» (общий сидер, предыдущий тест), делают тест
  непонятным и зависимым от порядка.
- **В тесте названо только существенное.** Если тест про отмену оплаченного заказа, в подготовке видно «оплачен»;
  адрес, имя покупателя и артикулы остаются значениями по умолчанию.
- **Значения по умолчанию валидны.** Объект из фабрики без параметров проходит все проверки домена и ограничения
  базы.
- **От случайного значения результат не зависит.** Всё, что влияет на ветвление, задаётся явно.
- **Минимум строк.** Один заказ с одной позицией, если тест не про количество. Лишние строки замедляют набор и
  прячут суть.
- **Справочники общие, сущности свои.** Статусы и города можно залить один раз; заказы и остатки — нет.

## Фабрики Eloquent

### Определение и состояния

```php
<?php

declare(strict_types=1);

namespace Database\Factories;

use App\Enums\OrderStatus;
use App\Models\Merchant;
use App\Models\Order;
use App\Models\OrderItem;
use App\Models\User;
use Illuminate\Database\Eloquent\Factories\Factory;

/**
 * @extends Factory<Order>
 */
final class OrderFactory extends Factory
{
    public function definition(): array
    {
        return [
            'user_id' => User::factory(),
            'merchant_id' => Merchant::factory(),
            'status' => OrderStatus::New,
            'total' => 1_990_00,
            'currency' => 'KZT',
            'paid_at' => null,
            'cancelled_at' => null,
        ];
    }

    public function paid(): static
    {
        return $this->state(fn (array $attributes): array => [
            'status' => OrderStatus::Paid,
            'paid_at' => now(),
        ]);
    }

    public function cancelled(string $reason = 'customer_request'): static
    {
        return $this->state(fn (array $attributes): array => [
            'status' => OrderStatus::Cancelled,
            'cancelled_at' => now(),
            'cancel_reason' => $reason,
        ]);
    }

    public function withItems(int $count = 1): static
    {
        return $this->has(OrderItem::factory()->count($count), 'items');
    }
}
```

Что здесь сделано намеренно:

- `status`, `total`, `currency` — константы, а не `fake()`: от них зависит поведение. `fake()` оставляют для имён,
  адресов и прочего «шума».
- Состояния названы языком предметной области и согласованы внутри: `paid()` выставляет и статус, и `paid_at`.
  Тест с `['status' => 'paid']` без даты оплаты создаёт заказ, которого в системе быть не может.
- Внешние ключи заданы фабриками (`User::factory()`): родитель создаётся только тогда, когда тест не передал
  своего.

### Использование в тесте

```php
<?php

declare(strict_types=1);

use App\Models\Merchant;
use App\Models\Offer;
use App\Models\Order;
use App\Models\User;
use Illuminate\Database\Eloquent\Factories\Sequence;

it('shows the buyer only own paid orders', function (): void {
    $buyer = User::factory()->create();
    Order::factory()->count(2)->paid()->for($buyer)->create();
    Order::factory()->for($buyer)->create();
    Order::factory()->paid()->create();

    $this->actingAs($buyer)
        ->getJson('/api/orders?status=paid')
        ->assertOk()
        ->assertJsonCount(2, 'data');
});

it('sorts offers by price within one merchant', function (): void {
    $merchant = Merchant::factory()->create();

    Offer::factory()
        ->count(3)
        ->recycle($merchant)
        ->state(new Sequence(
            ['price' => 300_00],
            ['price' => 100_00],
            ['price' => 200_00],
        ))
        ->create();

    $this->getJson("/api/merchants/{$merchant->id}/offers?sort=price")
        ->assertOk()
        ->assertJsonPath('data.*.price', [100_00, 200_00, 300_00]);
});
```

| Метод | Что делает |
| --- | --- |
| `make()` | Создаёт модель в памяти, без записи в БД |
| `create()` | Создаёт и сохраняет через `save()` |
| `count(n)` | Коллекция из `n` моделей |
| `state([...])`, `state(fn)` | Точечное переопределение атрибутов |
| `sequence(...)`, `new Sequence(...)` | Чередование значений по моделям; в замыкании доступен `$sequence->index` |
| `for($parent)` | Родитель для `belongsTo`; принимает модель или фабрику |
| `has($factory)`, `hasItems(3)` | Дочерние модели для `hasMany` |
| `hasAttached($factory, [...])` | Связь «многие ко многим» с атрибутами pivot |
| `recycle($model)` | Одна и та же модель подставляется во все связи этого типа в создаваемом графе |
| `afterMaking()`, `afterCreating()` | Колбэки; регистрируются в `configure()` или внутри состояния |
| `trashed()` | Встроенное состояние «мягко удалён» |

Массовое присваивание при создании через фабрику не ограничивается: `$fillable` на результат не влияет.

### Ловушки фабрик

- **Каскад родителей.** `Offer::factory()->count(50)->create()` при `merchant_id => Merchant::factory()` создаёт
  пятьдесят продавцов, а у каждого продавца — своего пользователя. Тест замедляется на порядок и проверяет не то,
  что задумано. Решение — `recycle()` или `for()`.
- **Несогласованный граф.** Заказ принадлежит продавцу A, а позиции ссылаются на офферы продавца B, потому что
  каждая фабрика создала своего. `recycle($merchant)` на верхнем уровне подставляет одного продавца во все связи.
- **`create()` там, где хватит `make()`.** Тесту на форматирование или расчёт запись в БД не нужна.
- **Случайность в существенном поле.** `fake()->boolean()` для `is_active`, `fake()->randomElement()` для статуса.
- **Коллизии уникальных полей.** `fake()->unique()` ограничен словарём и не знает о данных, созданных в другом
  процессе; для артикулов и email надёжнее счётчик или `Sequence`.
- **Фабрика отстала от схемы.** Новая обязательная колонка без значения в `definition()` ломает сразу сотни тестов —
  это сигнал нужный, чинить надо фабрику, а не тесты.
- **События модели.** Наблюдатели и события Eloquent при `create()` срабатывают: фабрика может отправить письмо
  или сообщение в шину, если фейки не включены.

## Builder и object mother для доменных объектов

Фабрика Eloquent заполняет строки таблицы и ничего не знает об инвариантах агрегата. Для кода, построенного по
[тактическому DDD](../../fundamentals/app-architecture/ddd/aggregates/index.md), данные создают через публичный
интерфейс домена: builder собирает объект теми же конструкторами и методами, что и прод.

```php
<?php

declare(strict_types=1);

namespace Tests\Support\Builders;

use App\Domain\Order\Money;
use App\Domain\Order\Order;
use App\Domain\Order\OrderId;
use App\Domain\Order\OrderLine;
use DateTimeImmutable;

final class OrderBuilder
{
    /** @var list<OrderLine> */
    private array $lines = [];
    private ?DateTimeImmutable $paidAt = null;
    private string $currency = 'KZT';

    public static function anOrder(): self
    {
        return new self();
    }

    public function withLine(string $sku, int $quantity, int $priceMinor): self
    {
        $clone = clone $this;
        $clone->lines[] = new OrderLine($sku, $quantity, new Money($priceMinor, $this->currency));

        return $clone;
    }

    public function paidAt(string $moment): self
    {
        $clone = clone $this;
        $clone->paidAt = new DateTimeImmutable($moment);

        return $clone;
    }

    public function build(): Order
    {
        $lines = $this->lines !== []
            ? $this->lines
            : [new OrderLine('SKU-1', 1, new Money(1_000_00, $this->currency))];
        $order = Order::place(OrderId::fromString('00000000-0000-7000-8000-000000000001'), $lines);

        if ($this->paidAt !== null) {
            $order->markPaid($this->paidAt);
        }

        return $order;
    }
}
```

В тесте это одна строка подготовки: `OrderBuilder::anOrder()->paidAt('2026-11-01 10:00:00')->build()`.

Builder неизменяемый (`clone` в каждом методе), поэтому общий «базовый» builder можно безопасно переиспользовать
в нескольких тестах. Оплаченный заказ получается вызовом `markPaid()`, то есть тем же путём, что и в проде:
состояние, недостижимое через домен, builder создать не может.

Object mother — тот же приём без параметров: `Orders::paidWithDelivery()`, `Users::blockedMerchant()`. Удобен, пока
персонажей пять-семь; когда тестам требуются вариации, mother начинает возвращать builder
(`Orders::paid()->withLine(...)`).

### В Go

Фабричная функция с функциональными опциями, `t.Helper()` и очисткой через `t.Cleanup`:

```go
package ordertest

import (
	"context"
	"testing"
	"time"

	"example.com/shop/internal/order"
)

type Option func(*order.Order)

func Paid(at time.Time) Option {
	return func(o *order.Order) {
		o.Status = order.StatusPaid
		o.PaidAt = &at
	}
}

func WithTotal(minor int64) Option {
	return func(o *order.Order) { o.TotalMinor = minor }
}

func Create(t *testing.T, repo order.Repository, opts ...Option) order.Order {
	t.Helper()

	o := order.Order{Status: order.StatusNew, TotalMinor: 100_000, Currency: "KZT"}
	for _, opt := range opts {
		opt(&o)
	}

	ctx := context.Background()
	if err := repo.Save(ctx, &o); err != nil {
		t.Fatalf("save order: %v", err)
	}
	t.Cleanup(func() {
		if err := repo.Delete(ctx, o.ID); err != nil {
			t.Errorf("delete order: %v", err)
		}
	})

	return o
}
```

Файлы данных в Go кладут в каталог `testdata` рядом с тестом: инструменты `go` игнорируют каталоги с таким именем
при сборке, а рабочий каталог теста равен каталогу пакета, так что путь `testdata/price.csv` относительный.

## Файловые фикстуры

Файлы оправданы там, где данные приходят извне и их форма не под контролем команды: ответ платёжного провайдера,
прайс-лист продавца, тело события из шины.

Правила:

- Фикстура — настоящий ответ, записанный с песочницы или прода, с вычищенными секретами и персональными данными.
  Выдуманный JSON проверяет представление автора о формате.
- Рядом хранят, откуда и когда она снята (имя файла или README в каталоге). Версия формата — в имени.
- Фикстуру события сверяют со схемой: тот же файл используется в [контрактном тесте](../contract-testing/index.md),
  иначе она устареет вместе с тестом, который на неё опирается.
- Один файл — один случай. Общая фикстура на тридцать тестов не редактируется без поломок.
- Большие эталоны выходных данных — это уже [snapshot-тесты](../snapshot-testing/index.md) со своими правилами.

## Справочники и сидеры

Данные, которые код только читает (статусы, регионы, категории), заливают один раз на базу процесса.

- `$this->seed()` запускает `DatabaseSeeder`, `$this->seed(OrderStatusSeeder::class)` — конкретный сидер или массив
  сидеров.
- Атрибут `#[Seed]` на базовом `TestCase` запускает `DatabaseSeeder` для тестов с `RefreshDatabase`; `#[Seeder(...)]`
  указывает конкретный класс.
- При параллельном запуске справочники заливают в `ParallelTesting::setUpTestDatabase()` — один раз на базу
  процесса.
- Справочник, без которого приложение не работает и в проде, надёжнее вносить миграцией: тогда его не нужно помнить
  ни в тестах, ни при развёртывании нового окружения.
- Тестовый сидер не должен зависеть от продового `DatabaseSeeder` с демо-данными: тесты начнут опираться на
  «пользователя с id 1».

## Идентификаторы и время в данных

- На конкретный `id` тест не опирается: последовательности не откатываются вместе с транзакцией. Идентификатор берут
  из созданной модели.
- UUID и другие генерируемые значения, попадающие в ассерты и снапшоты, фиксируют:
  `Str::createUuidsUsing(fn () => ...)`, `Str::freezeUuids()`.
- Даты в данных задают относительно замороженного «сейчас» (`travelTo`), а не `now()->subDays(3)` от системных часов
  (см. [flaky-тесты](../flaky-tests/index.md)).

## Данные для стендов, E2E и нагрузки

| Задача | Источник данных | Замечания |
| --- | --- | --- |
| E2E на stage | Создаются сценарием через API перед тестом, уникальные на запуск | Общие «тестовые пользователи» дают взаимное влияние прогонов |
| Проверка миграции на объёме | Обезличенный слепок прода | Время `ALTER` и блокировки на пустой базе ничего не говорят |
| Планы запросов | Слепок или генерация с реалистичным распределением | Планировщик выбирает план по статистике; на ста строках всегда Seq Scan |
| Нагрузка | Слепок плюс генерация до целевого объёма | Подробно — в [Load Testing](../load-testing/index.md) |
| Ручная проверка, демо | Сидер с демо-данными | Отдельный от тестовых справочников |

Объём для проверки плана можно сгенерировать средствами PostgreSQL:

```sql
INSERT INTO offers (merchant_id, sku, price, is_active, created_at)
SELECT
    (random() * 499)::int + 1,
    'SKU-' || g,
    (random() * 500000)::int + 1000,
    random() < 0.8,
    now() - (random() * interval '365 days')
FROM generate_series(1, 2000000) AS g;

ANALYZE offers;
```

Равномерное `random()` даёт равномерное распределение, а в проде оно перекошено: у пяти продавцов половина офферов.
Если запрос чувствителен к перекосу, распределение воспроизводят (например, степенью: `(random() ^ 3 * 499)::int`).

Обезличивание слепка прода:

- персональные данные (телефоны, email, адреса, имена) заменяют до того, как дамп покидает продовый контур;
- замена детерминированная (хеш с солью), чтобы сохранились связи и уникальность;
- токены, пароли, ключи интеграций и платёжные реквизиты вырезают полностью;
- свободный текст (комментарии к заказу, обращения) тоже содержит персональные данные — его обнуляют или генерируют;
- список таблиц и колонок с правилом маскировки хранят в репозитории и проверяют в CI на новые колонки.

## Типичные ошибки

- Общий сидер с сущностями, которые тесты меняют: тесты проходят по одному и падают вместе.
- Тест опирается на `id = 1` или на запись, созданную соседним тестом.
- В подготовке двадцать полей, и не видно, какие два из них важны.
- Состояние задано набором полей в каждом тесте вместо именованного состояния фабрики.
- Фабрика создаёт объект, который домен создать не позволяет.
- Сотня лишних строк «на всякий случай»; каскад родителей, созданный по невнимательности.
- Выдуманные фикстуры внешних API; фикстура события, не сверяемая со схемой.
- Дамп прода с персональными данными на ноутбуках и стендах.
- План запроса проверен на таблице из ста строк.

## Чек-лист

- Каждый тест создаёт свои сущности; общие — только справочники.
- В подготовке теста названо только существенное; остальное — значения фабрики или builder'а.
- Значения по умолчанию детерминированы там, где от них зависит поведение.
- Состояния фабрик согласованы и названы языком предметной области.
- Для агрегатов есть builder, работающий через публичный интерфейс домена.
- Фикстуры внешних форматов сняты с реальных ответов, подписаны и сверяются с контрактом.
- Слепки прода обезличиваются по списку правил из репозитория.
- Данные E2E уникальны на запуск и создаются через API.

## См. также

- [Integration Testing](../integration-testing/index.md) — изоляция данных, база на процесс.
- [PHP Testing](../php-testing/index.md), [Unit Testing](../unit-testing/index.md),
  [Flaky-тесты](../flaky-tests/index.md), [Property-Based Testing](../property-based/index.md),
  [Snapshot Testing](../snapshot-testing/index.md).
- [Eloquent](../../languages/php/laravel/eloquent/index.md) — модели, события, связи.
- [Агрегаты](../../fundamentals/app-architecture/ddd/aggregates/index.md) — инварианты, которые не должна обходить
  подготовка данных.
- [EXPLAIN в PostgreSQL](../../databases/relational/postgres/explain/index.md) — почему план зависит от объёма
  и статистики.

## Источники

- [Laravel 13.x: Eloquent Factories](https://laravel.com/docs/13.x/eloquent-factories)
- [Laravel 13.x: Database Testing](https://laravel.com/docs/13.x/database-testing)
- [Laravel 13.x: Database Seeding](https://laravel.com/docs/13.x/seeding)
- [Martin Fowler: ObjectMother](https://martinfowler.com/bliki/ObjectMother.html)
- [Nat Pryce: Test Data Builders](http://www.natpryce.com/articles/000714.html)
- [xUnit Test Patterns: Fresh Fixture](http://xunitpatterns.com/Fresh%20Fixture.html) и
  [Shared Fixture](http://xunitpatterns.com/Shared%20Fixture.html)
- [PostgreSQL 18: Set Returning Functions](https://www.postgresql.org/docs/18/functions-srf.html)
