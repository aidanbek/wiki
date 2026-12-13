# PHP Testing: PHPUnit, Pest и тесты в Laravel

Практический справочник по тестам в PHP: структура теста, data providers и datasets, тестовые двойники, тесты с
базой данных и HTTP в Laravel, фейки, параллельный запуск, покрытие и мутационное тестирование.

Версии на декабрь 2026: PHPUnit 13 (текущая линия 13.5, PHP 8.4+; PHPUnit 12 с PHP 8.3+ ещё на bugfix-поддержке
до февраля 2027), Pest 5 (PHP 8.4+, поверх PHPUnit 13), Laravel 13 (в шаблоне приложения — PHPUnit 12.5),
Infection 0.35 (PHP 8.3+).

## PHPUnit или Pest

Pest — надстройка над PHPUnit: тот же раннер, ассерты и `phpunit.xml`, другой синтаксис записи тестов и набор
плагинов (архитектурные тесты, встроенное мутационное тестирование). Оба формата могут жить в одном проекте.

- PHPUnit: класс на тестируемый класс, обычный PHP, полная поддержка IDE и статического анализа.
- Pest: функции `test()`/`it()` и цепочки `expect()`, меньше шаблонного кода; `$this` внутри замыкания
  привязывается к TestCase неявно, что хуже видно анализатору.

Выбор — вопрос соглашения команды, а не возможностей; смешивать стили внутри одного каталога не стоит.

## Структура теста

```php
namespace Tests\Unit;

use App\Pricing\Discount;
use InvalidArgumentException;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\Attributes\Test;
use PHPUnit\Framework\TestCase;

final class DiscountTest extends TestCase
{
    #[Test]
    public function it_applies_percentage_to_total(): void
    {
        $discount = new Discount(percent: 10);

        $result = $discount->apply(20000);

        $this->assertSame(18000, $result);
    }

    #[Test]
    public function it_rejects_percent_above_hundred(): void
    {
        $this->expectException(InvalidArgumentException::class);

        new Discount(percent: 101);
    }

    #[Test]
    #[DataProvider('totals')]
    public function it_never_returns_negative_total(int $total, int $percent, int $expected): void
    {
        $this->assertSame($expected, (new Discount($percent))->apply($total));
    }

    public static function totals(): iterable
    {
        yield 'zero total' => [0, 50, 0];
        yield 'full discount' => [1000, 100, 0];
        yield 'rounding down' => [999, 10, 899];
    }
}
```

- Тестовый метод — `public`, с префиксом `test` или атрибутом `#[Test]`. Метаданные задаются атрибутами из
  `PHPUnit\Framework\Attributes`.
- Три блока — подготовка, действие, проверка (см. [unit testing](../unit-testing/index.md)).
- `assertSame` сравнивает строго (`===`), `assertEquals` — нестрого: `assertEquals(0, null)` пройдёт. По
  умолчанию берут `assertSame`.
- `expectException()` вызывают до действия; всё, что после бросившей строки, не выполнится.
- Data provider — `public static` метод, возвращающий iterable; ключи становятся именами наборов и печатаются
  при падении. Провайдеры выполняются до `setUp()`, поэтому в них нельзя обращаться к свойствам теста и
  создавать моки.

То же на Pest:

```php
use App\Pricing\Discount;

it('applies percentage to total', function () {
    expect((new Discount(percent: 10))->apply(20000))->toBe(18000);
});

it('rejects percent above hundred', function () {
    new Discount(percent: 101);
})->throws(InvalidArgumentException::class);

it('never returns negative total', function (int $total, int $percent, int $expected) {
    expect((new Discount($percent))->apply($total))->toBe($expected);
})->with([
    'zero total' => [0, 50, 0],
    'full discount' => [1000, 100, 0],
    'rounding down' => [999, 10, 899],
]);
```

Datasets в Pest: inline через `->with([...])`; общие — `dataset('emails', [...])` в `tests/Datasets` и ссылка
по имени; элементы-замыкания (bound datasets) вычисляются после `beforeEach()` и могут создавать модели;
несколько `->with()` подряд дают декартово произведение.

## Тестовые двойники

Термины — в [mocking](../mocking/index.md). В PHPUnit различие закреплено в API:

```php
namespace Tests\Unit;

use App\Billing\ExchangeRates;
use App\Billing\InvoiceMailer;
use App\Billing\InvoiceService;
use PHPUnit\Framework\TestCase;

final class InvoiceServiceTest extends TestCase
{
    public function test_converts_total_using_current_rate(): void
    {
        $rates = $this->createStub(ExchangeRates::class);
        $rates->method('rate')->willReturn(500.0);

        $service = new InvoiceService($rates, $this->createStub(InvoiceMailer::class));

        $this->assertSame(50000, $service->totalInKzt(usd: 100));
    }

    public function test_sends_invoice_once(): void
    {
        $rates = $this->createStub(ExchangeRates::class);
        $rates->method('rate')->willReturn(500.0);

        $mailer = $this->createMock(InvoiceMailer::class);
        $mailer->expects($this->once())
            ->method('send')
            ->with('client@example.com', 50000);

        (new InvoiceService($rates, $mailer))->issue('client@example.com', usd: 100);
    }
}
```

- `createStub()` — подставить значения (косвенный вход); `createMock()` — ещё и проверить взаимодействие
  (косвенный выход). Stub, на котором не проверяют вызовы, не делает тест зависимым от реализации.
- Ответы: `willReturn()`, `willReturnMap()`, `willReturnCallback()`, `willThrowException()`. Число вызовов:
  `once()`, `exactly(n)`, `never()`.
- Нельзя подменить `final`-классы и enum; `final`, `private` и `static` методы не подменяются. Отсюда правило:
  зависимость, которую нужно подменять, объявляют интерфейсом.
- В PHPUnit 13 `any()` и `with()` без `expects()` объявлены deprecated и исчезнут в 14.
- Чем больше в тесте `expects()`, тем сильнее он повторяет реализацию. Для собственных зависимостей с простой
  логикой fake (реализация интерфейса в памяти) обычно устойчивее мока.

В Laravel-тестах вместо этого чаще используют Mockery через хелперы TestCase: `$this->mock(Service::class, fn
(MockInterface $mock) => $mock->expects('process'))` создаёт мок и регистрирует его в контейнере; есть
`partialMock()` и `spy()`.

## Тесты с БД в Laravel

```php
namespace Tests\Feature;

use App\Models\Order;
use App\Models\User;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Tests\TestCase;

final class OrderListTest extends TestCase
{
    use RefreshDatabase;

    public function test_user_sees_only_own_orders(): void
    {
        $user = User::factory()->create();
        Order::factory()->count(2)->for($user)->create();
        Order::factory()->create();

        $this->expectsDatabaseQueryCount(3);

        $response = $this->actingAs($user)->getJson('/api/orders');

        $response->assertOk()->assertJsonCount(2, 'data');
        $this->assertDatabaseCount('orders', 3);
    }
}
```

Как сбрасывать БД между тестами:

| Трейт | Как работает | Скорость |
| --- | --- | --- |
| `RefreshDatabase` | Мигрирует, если схема не актуальна, затем оборачивает каждый тест в транзакцию и откатывает её | Быстро |
| `DatabaseTransactions` | Только транзакция с откатом, схему не трогает | Быстро |
| `DatabaseMigrations` | Полная миграция на каждый тест | Медленно |
| `DatabaseTruncation` | Очистка таблиц между тестами | Медленно |

Следствия транзакционной изоляции:

- Тест не увидит данных из другого соединения с БД — и наоборот: процесс, читающий ту же БД снаружи (браузерный
  тест, отдельный воркер), не увидит незакоммиченных данных теста.
- Поведение блокировок и конкурирующих транзакций так не проверить: настоящего коммита в тесте нет.
- Записи, созданные тестами без этого трейта, остаются в БД и ломают соседние тесты.

Шаблон приложения Laravel 13 по умолчанию запускает тесты на SQLite `:memory:` (`phpunit.xml`). Если в проде
PostgreSQL или MySQL, тесты проверяют другой диалект: JSON-операторы, блокировки, типы, поведение уникальных
индексов отличаются. Для проекта с содержательным SQL тестовую БД делают той же СУБД, что и в проде
(см. [integration testing](../integration-testing/index.md)).

Фабрики: `User::factory()->create()` пишет в БД, `->make()` создаёт объект без записи, `->count(3)`,
`->state([...])` и именованные состояния задают вариации, `->for($user)` и `->has(...)` — отношения. Тест
задаёт только те атрибуты, которые для него существенны; остальное — значения фабрики.

`expectsDatabaseQueryCount(n)` закрепляет число запросов и ловит N+1 в регрессии; вместе с
`Model::preventLazyLoading()` (см. [Eloquent](../../languages/php/laravel/eloquent/index.md)) это дешёвая
защита производительности.

## HTTP-тесты

```php
namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Tests\TestCase;

final class CreateOrderTest extends TestCase
{
    use RefreshDatabase;

    public function test_it_creates_order(): void
    {
        $user = User::factory()->create();

        $response = $this->actingAs($user)->postJson('/api/orders', [
            'items' => [['sku' => 'A-1', 'quantity' => 2]],
        ]);

        $response
            ->assertCreated()
            ->assertJsonPath('data.status', 'new')
            ->assertJsonStructure(['data' => ['id', 'status', 'items']]);

        $this->assertDatabaseHas('orders', ['user_id' => $user->id, 'status' => 'new']);
    }

    public function test_it_validates_items(): void
    {
        $this->actingAs(User::factory()->create())
            ->postJson('/api/orders', ['items' => []])
            ->assertUnprocessable()
            ->assertJsonValidationErrors(['items']);
    }

    public function test_guest_is_rejected(): void
    {
        $this->postJson('/api/orders', [])->assertUnauthorized();
    }
}
```

Запрос не идёт по сети: фреймворк создаёт объект запроса и пропускает его через ядро в том же процессе.
Проверяется весь путь — маршрут, middleware, валидация, контроллер, БД, сериализация ответа. На каждый
эндпоинт нужны как минимум успешный сценарий, отказ валидации и отказ авторизации. Ассерты по структуре
(`assertJsonPath`, `assertJsonStructure`) устойчивее сравнения всего тела.

## Фейки: Queue, Http и остальные

Фейк подменяет сервис фреймворка реализацией, которая записывает обращения вместо выполнения.

```php
namespace Tests\Feature;

use App\Jobs\CapturePayment;
use App\Models\Order;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Http\Client\Request;
use Illuminate\Support\Facades\Http;
use Illuminate\Support\Facades\Queue;
use Tests\TestCase;

final class CheckoutTest extends TestCase
{
    use RefreshDatabase;

    public function test_checkout_queues_payment_capture(): void
    {
        Queue::fake();
        $order = Order::factory()->create();

        $this->actingAs($order->user)->postJson("/api/orders/{$order->id}/checkout")->assertOk();

        Queue::assertPushed(CapturePayment::class, fn (CapturePayment $job) => $job->order->is($order));
        Queue::assertPushedOn('payments', CapturePayment::class);
    }

    public function test_capture_calls_gateway_once(): void
    {
        Http::preventStrayRequests();
        Http::fake([
            'gateway.example.com/*' => Http::response(['status' => 'captured'], 200),
        ]);
        $order = Order::factory()->create();

        CapturePayment::dispatchSync($order);

        Http::assertSentCount(1);
        Http::assertSent(fn (Request $request) => $request->hasHeader('Idempotency-Key')
            && $request['amount'] === $order->total);
    }
}
```

- `Queue::fake()` не выполняет задачи. Тест эндпоинта проверяет, что задача поставлена; логику задачи
  проверяет отдельный тест, вызывающий её напрямую (`dispatchSync` или `handle()`).
- `Http::preventStrayRequests()` бросает исключение на любой запрос без фейка. Его включают глобально в
  базовом TestCase: тест, который случайно ходит во внешний API, должен падать, а не быть медленным и
  нестабильным.
- `Http::sequence()` задаёт серию ответов — так проверяют ретраи: первый ответ 500, второй 200.
- Аналогично устроены `Event::fake()`, `Mail::fake()`, `Notification::fake()`, `Bus::fake()`,
  `Storage::fake('disk')`. После `Event::fake()` слушатели не выполняются вообще, включая события моделей:
  фабрики, зависящие от них, вызывают до фейка либо фейкают только нужные события (`Event::fake([...])`).
- Время: `$this->travelTo($date)`, `$this->travel(5)->minutes()` — вместо `sleep()`.
- Поведение задачи в очереди (release, delete, fail) проверяют через
  `(new Job)->withFakeQueueInteractions()` и `assertReleased()`.

Граница фейков: они проверяют, что приложение вызвало фреймворк правильно, но не то, что внешняя система
приняла сообщение. Формат сообщений между сервисами закрывают
[контрактные тесты](../contract-testing/index.md).

## Запуск

```shell
php artisan test
php artisan test --testsuite=Feature --stop-on-failure
php artisan test --filter=CreateOrderTest
php artisan test --parallel --processes=4
php artisan test --parallel --recreate-databases
php artisan test --profile
php artisan test --coverage --min=80
vendor/bin/phpunit --filter test_it_creates_order
vendor/bin/pest --parallel
```

Параллельный запуск требует пакета `brianium/paratest`. По умолчанию создаётся по процессу на ядро; для каждого
Laravel создаёт и мигрирует отдельную БД с суффиксом токена процесса (`app_test_1`, `app_test_2`), между
запусками базы сохраняются. Что ломается при переходе на параллельный запуск:

- Общие ресурсы вне БД: файлы в `storage`, ключи Redis, фиксированные порты. Их разделяют по
  `ParallelTesting::token()` или хуками `ParallelTesting::setUpProcess()`/`setUpTestDatabase()`.
- Тесты, зависящие от порядка выполнения или от данных соседнего теста. Параллельный запуск такие зависимости
  только проявляет — они были и раньше.

`--profile` печатает десять самых медленных тестов: с них начинают ускорение набора.

## Покрытие и мутационное тестирование

Покрытие требует Xdebug или PCOV. `--min` роняет сборку при падении ниже
порога. Процент покрытия показывает, какие строки выполнялись, но не то, что их поведение проверено: тест без
ассертов даёт то же покрытие. Поэтому порог полезен как защита от регресса, а не как цель.

Качество проверок измеряет мутационное тестирование (принцип — в
[mutation testing](../mutation-testing/index.md)). Для PHP это Infection:

```json
{
    "source": {
        "directories": ["app"]
    },
    "timeout": 10,
    "threads": "max",
    "minMsi": 70,
    "minCoveredMsi": 85
}
```

```shell
vendor/bin/infection --threads=max --show-mutations
vendor/bin/infection --git-diff-lines --git-diff-base=origin/main --min-covered-msi=85 --logger-github
```

- Конфигурация — `infection.json5`. Метрики: MSI — доля побеждённых мутантов (убитые, по таймауту и с ошибкой)
  от всех; Covered Code MSI — то же, но только среди мутантов в покрытом коде; Mutation Code Coverage — доля
  мутантов, до которых тесты вообще доходят.
- Полный прогон дорог. В CI запускают на изменённых строках (`--git-diff-lines`), полный — по расписанию.
- `--static-analysis-tool=phpstan` помечает убитыми мутантов, которых ловит статический анализ.
- Низкий Covered Code MSI при высоком покрытии — тесты исполняют код, но мало проверяют.
- У Pest есть встроенный аналог: `vendor/bin/pest --mutate --parallel --min=70`, с указанием целей через
  `covers()` или `mutates()` в тестовом файле.

## См. также

- [Unit Testing](../unit-testing/index.md), [Mocking](../mocking/index.md),
  [Integration Testing](../integration-testing/index.md), [Mutation Testing](../mutation-testing/index.md).
- [Laravel](../../languages/php/laravel/index.md) — контейнер, Eloquent, очереди.
- [Static Analysis](../../languages/php/static-analysis/index.md) — PHPStan как дополнение к тестам.
- [Пайплайн Laravel-сервиса в GitLab CI](../../tools-and-setup/ci-cd/gitlab-ci/laravel-pipeline/index.md) —
  тесты с PostgreSQL и Redis в `services`, junit и покрытие.

## Источники

- [PHPUnit: Supported Versions](https://phpunit.de/supported-versions.html)
- [PHPUnit 13 Manual: Writing Tests](https://docs.phpunit.de/en/13.0/writing-tests-for-phpunit.html) и
  [Test Doubles](https://docs.phpunit.de/en/13.0/test-doubles.html)
- [Pest: Datasets](https://pestphp.com/docs/datasets) и [Mutation Testing](https://pestphp.com/docs/mutation-testing)
- [Laravel 13.x: Testing](https://laravel.com/docs/13.x/testing), [Database Testing](https://laravel.com/docs/13.x/database-testing),
  [HTTP Tests](https://laravel.com/docs/13.x/http-tests), [Mocking](https://laravel.com/docs/13.x/mocking)
- [Laravel 13.x: HTTP Client — Testing](https://laravel.com/docs/13.x/http-client) и
  [Queues — Testing](https://laravel.com/docs/13.x/queues)
- [Infection: Guide](https://infection.github.io/guide/index.html) и
  [Command Line Options](https://infection.github.io/guide/command-line-options.html)
