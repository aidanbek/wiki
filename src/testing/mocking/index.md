# Mocking

Тестовый дублёр (test double) — объект, который в тесте стоит на месте настоящей зависимости. Слово «мок» в быту
означает любой дублёр, но видов пять, и выбор между ними определяет, что тест проверяет и как он переживает
рефакторинг. Синтаксис `createStub()`/`createMock()` и Mockery — в [PHP Testing](../php-testing/index.md); здесь —
классификация, критерии выбора и случаи, когда мок вреден.

## Пять видов дублёров

Классификация Джерарда Месароша (xUnit Test Patterns):

| Вид | Что делает | Что проверяет тест | Пример |
| --- | --- | --- | --- |
| Dummy | Ничего; занимает место обязательного аргумента | Ничего о нём | Логгер, который тестируемый путь не вызывает |
| Stub | Возвращает заданные значения (косвенный вход) | Результат тестируемого кода | Курс валюты всегда 500 |
| Spy | Stub, который записывает вызовы | Записанное — после действия | Список отправленных уведомлений |
| Mock | Заранее знает, какие вызовы ожидаются, и сам падает при расхождении | Взаимодействие — ожидания заданы до действия | `expects($this->once())->method('send')` |
| Fake | Рабочая упрощённая реализация | Результат и состояние | Репозиторий в памяти, `Storage::fake()` |

Dummy, stub и fake подставляют данные; spy и mock наблюдают за исходящими вызовами. Отсюда первое правило: вызовы,
которые возвращают данные (запросы), заменяют стабом и не проверяют; проверять имеет смысл только вызовы с побочным
эффектом, видимым снаружи (команды): отправка письма, публикация события, списание денег.

## Проверка состояния и проверка поведения

- **State verification** — после действия тест смотрит на результат: возвращённое значение, состояние объекта,
  содержимое fake-хранилища.
- **Behavior verification** — тест проверяет, какие вызовы тестируемый код сделал у зависимостей.

Один сценарий — резерв остатка при оформлении заказа — двумя способами:

```php
<?php

declare(strict_types=1);

namespace Tests\Unit\Stock;

use App\Stock\ReserveStock;
use App\Stock\StockRepository;
use PHPUnit\Framework\TestCase;
use Tests\Fakes\InMemoryStockRepository;

final class ReserveStockTest extends TestCase
{
    public function test_state_reserved_quantity_is_subtracted_from_available(): void
    {
        $stock = new InMemoryStockRepository([501 => 3]);

        (new ReserveStock($stock))->handle(offerId: 501, quantity: 2);

        $this->assertSame(1, $stock->available(501));
    }

    public function test_behavior_repository_receives_decrement(): void
    {
        $stock = $this->createMock(StockRepository::class);
        $stock->method('available')->willReturn(3);
        $stock->expects($this->once())->method('decrement')->with(501, 2);

        (new ReserveStock($stock))->handle(offerId: 501, quantity: 2);
    }
}
```

Первый тест переживёт любую перестройку `ReserveStock`: замену `decrement` на один атомарный `UPDATE`, объединение
двух вызовов в один. Второй сломается, хотя поведение не изменилось, — и пройдёт, если `decrement` перестанет
работать. Проверка поведения фиксирует способ, а не результат.

Проверка поведения уместна там, где вызов и есть результат: у системы нет состояния, по которому его можно
увидеть.

```php
public function test_payment_is_captured_once_with_idempotency_key(): void
{
    $gateway = $this->createMock(PaymentGateway::class);
    $gateway->expects($this->once())
        ->method('capture')
        ->with($this->identicalTo('order-9001'), 12500);

    (new CaptureOrderPayment($gateway))->handle(orderId: 9001, amount: 12500);
}
```

## Что подменять

| Зависимость | Дублёр | Почему |
| --- | --- | --- |
| Value objects, сущности, коллекции | Никакой — настоящие объекты | Дёшевы, детерминированы, мок только скрывает ошибки |
| Соседний класс того же модуля | Настоящий | Это деталь реализации; мок привязывает тест к структуре кода |
| Репозиторий в unit-тесте доменной логики | Fake в памяти | Проверка состояния, устойчивость к рефакторингу |
| Репозиторий в feature-тесте | Настоящая БД | Ошибки живут в SQL |
| Свой порт к внешней системе (`PaymentGateway`, `SmsSender`) | Stub для ответов, mock или spy для команд | Граница процесса, недетерминизм, деньги |
| Сервисы фреймворка (очередь, почта, диск) | Фейки Laravel | Готовые, поддерживаются вместе с фреймворком |
| Время, случайность, генерация идентификаторов | Управляемые часы, фиксированный генератор | Детерминизм |
| Чужая библиотека, SDK, HTTP-клиент | Не подменять напрямую — см. ниже | Тест закрепит ваше представление о чужом API |

Граница проходит по школам unit-тестирования: классическая подменяет только то, что делает тест медленным или
недетерминированным, лондонская — всех соседей класса (см. [unit testing](../unit-testing/index.md)). Для
прикладного кода на Laravel практичнее классическая.

## Когда мок вреден

- **Мок внутреннего соседа.** Тест повторяет реализацию: порядок и число вызовов. Любой рефакторинг его ломает,
  любой дефект, сохраняющий последовательность вызовов, проходит.
- **Мок возвращает мок.** `$order->getCustomer()->getAddress()->getCity()` в виде трёх вложенных моков — признак
  того, что код нарушает закон Деметры, а тест это цементирует.
- **Мок того, что возвращает данные.** `expects($this->once())` на запросе запрещает коду кэшировать или читать
  дважды без всякой причины.
- **Частичный мок тестируемого класса.** `partialMock()` на самом объекте теста означает, что класс делает
  слишком много; часть нужно вынести в зависимость.
- **Мок цепочки query builder или Eloquent-модели.** Тест проверяет, что код вызвал `where`, а не что запрос
  возвращает нужные строки. Запросы тестируют на базе.
- **Тавтология.** Stub возвращает X, тест проверяет, что вернулся X. Проверен инструмент для моков.
- **Мок вместо исправления дизайна.** Потребовалось подменить `static`-метод, `new` внутри метода или глобальное
  состояние — зависимость нужно сделать явной.

Признак перебора: в тесте больше строк настройки моков, чем проверок, а название теста описывает вызовы
(«вызывает репозиторий и диспетчер»), а не поведение («резерв уменьшает доступный остаток»).

## Don't mock what you don't own

Мок чужого интерфейса — SDK платёжного шлюза, клиента Elasticsearch, Guzzle — записывает в тест предположение о
том, как чужой код себя ведёт. Автор библиотеки меняет поведение, тесты остаются зелёными, прод падает.

Порядок действий:

1. Определить свой интерфейс в терминах предметной области: `PaymentGateway::capture(string $key, int $amount)`.
2. Написать тонкий адаптер к чужой библиотеке, реализующий этот интерфейс.
3. В unit-тестах подменять свой интерфейс — он принадлежит вам, и его смысл определяете вы.
4. Адаптер проверять интеграционным тестом: на уровне HTTP через `Http::fake()` с ответами, записанными с настоящего
   провайдера, плюс [контрактом](../contract-testing/index.md) или прогоном против песочницы по расписанию.

Тот же принцип для фреймворка: его сервисы подменяют фейками, которые поставляет сам фреймворк, а не моками его
внутренних классов.

## Самодельный fake и его проверка

Fake — обычный класс, реализующий интерфейс. Он быстрее мока в написании тестов и не привязан к их структуре.

```php
<?php

declare(strict_types=1);

namespace Tests\Fakes;

use App\Stock\OutOfStock;
use App\Stock\StockRepository;

final class InMemoryStockRepository implements StockRepository
{
    /** @param array<int, int> $available */
    public function __construct(private array $available = [])
    {
    }

    public function available(int $offerId): int
    {
        return $this->available[$offerId] ?? 0;
    }

    public function decrement(int $offerId, int $quantity): void
    {
        if ($this->available($offerId) < $quantity) {
            throw new OutOfStock($offerId);
        }

        $this->available[$offerId] -= $quantity;
    }
}
```

Риск fake — расхождение с настоящей реализацией. Его закрывают одним набором тестов на интерфейс, который
запускается против обеих реализаций:

```php
<?php

declare(strict_types=1);

use App\Catalog\Offer;
use App\Stock\EloquentStockRepository;
use App\Stock\OutOfStock;
use App\Stock\StockRepository;
use Tests\Fakes\InMemoryStockRepository;

dataset('stock repositories', [
    'in memory' => [fn () => new InMemoryStockRepository([501 => 3])],
    'eloquent' => [function () {
        Offer::factory()->create(['id' => 501, 'stock' => 3]);

        return app(EloquentStockRepository::class);
    }],
]);

it('decrements available stock', function (StockRepository $stock) {
    $stock->decrement(501, 2);

    expect($stock->available(501))->toBe(1);
})->with('stock repositories');

it('refuses to go below zero', function (StockRepository $stock) {
    expect(fn () => $stock->decrement(501, 4))->toThrow(OutOfStock::class);
})->with('stock repositories');
```

## Фейки Laravel

Фейки фреймворка по классификации — spy или fake: подменяют сервис, записывают обращения и дают ассерты после
действия. Тест проверяет исходящую команду, не описывая заранее цепочку вызовов.

| Фейк | Что подменяет | Ключевые ассерты | На что обратить внимание |
| --- | --- | --- | --- |
| `Queue::fake()` | Постановку задач в очередь | `assertPushed`, `assertPushedOn`, `assertNothingPushed` | Задачи не выполняются; их логику тестируют отдельно |
| `Bus::fake()` | Диспетчер команд: задачи, цепочки, пакеты | `assertDispatched`, `assertChained`, `assertBatched` | Нужен для цепочек и batch; `Queue::fake()` их структуру не видит |
| `Event::fake()` | Диспетчер событий | `assertDispatched`, `assertNotDispatched`, `assertListening` | Слушатели и события моделей не выполняются; фейкать список событий |
| `Mail::fake()` | Отправку писем | `assertSent`, `assertQueued` | Письмо через `queue()` проверяет `assertQueued`, а не `assertSent` |
| `Notification::fake()` | Каналы уведомлений | `assertSentTo`, `assertCount` | Проверять получателя и канал |
| `Storage::fake('s3')` | Диск | `assertExists`, `assertMissing` | Локальный временный диск: поведение S3 (права, консистентность) не воспроизводится |
| `Http::fake()` | Исходящие запросы HTTP-клиента Laravel | `assertSent`, `assertSentCount`, `assertNothingSent` | Включать `Http::preventStrayRequests()`; запросы через «голый» Guzzle не перехватываются |
| `Process::fake()` | Запуск внешних процессов | `assertRan`, `assertDidntRun` | — |
| `Exceptions::fake()` | Обработчик исключений | `assertReported`, `assertNotReported` | Проверка, что ошибка ушла в отчёт, а не проглочена |
| `Sleep::fake()` | Паузы `Sleep::for()` | `assertSequence`, `assertSleptTimes` | Работает только для пауз через класс `Sleep` |
| `travelTo()`, `freezeTime()` | Текущее время `now()` | — | Не влияет на `NOW()` в БД и TTL в Redis |

Фасад без готового фейка подменяют через Mockery: `Cache::expects('get')->with('key')->andReturn('value')` либо
`Cache::spy()` с последующим `Cache::shouldHaveReceived('put')`. Свой сервис в контейнере — `$this->mock()`,
`$this->spy()`, `$this->instance()`. Документация отдельно предупреждает: фасад `Request` не мокают — данные
передают в HTTP-методы теста; вместо мока `Config` вызывают `Config::set()`.

Граница фейков: они доказывают, что приложение правильно обратилось к фреймворку. Что задача сериализуется,
сообщение дошло до брокера, а файл лёг в S3 с нужными правами, они не доказывают — это область
[интеграционных тестов](../integration-testing/index.md).

## В Go

В Go интерфейс объявляют на стороне потребителя и держат маленьким, поэтому самодельный fake на десяток строк —
обычная практика, а библиотеки моков нужны реже. `testify/mock` и генераторы (`mockery`, `go.uber.org/mock`)
используют для проверки исходящих команд; для HTTP-зависимостей — `httptest.NewServer` (см.
[Testing and Profiling](../../languages/go/testing-and-profiling/index.md)).

## Типичные ошибки

- Все дублёры создаются через `createMock()`; PHPUnit для дублёра без ожиданий предлагает `createStub()`.
- Ожидания на вызовах, возвращающих данные.
- Мок HTTP-клиента или SDK вместо своего порта.
- Fake без общего набора тестов с настоящей реализацией.
- `Event::fake()` без аргументов ломает фабрики и наблюдателей моделей.
- `Queue::fake()` в тесте, который должен проверить работу задачи.
- Моки `final`-классов через обходные расширения вместо выделения интерфейса.
- Время и случайность не подменены, тест зависит от часов.

## Чек-лист

- Запросы — stub или fake без ожиданий; ожидания только на командах с внешним эффектом.
- Подменяются свои интерфейсы; чужие библиотеки закрыты адаптером.
- Для хранилищ в unit-тестах — fake, проверенный общим набором тестов.
- Сервисы фреймворка — его фейками; `Http::preventStrayRequests()` включён.
- Название теста описывает поведение, а не вызовы.
- Каждый мок внешней системы подкреплён интеграционным или контрактным тестом.

## См. также

- [Unit Testing](../unit-testing/index.md) — школы unit-тестирования и определение «unit».
- [PHP Testing](../php-testing/index.md) — API дублёров PHPUnit, Mockery, примеры фейков.
- [Contract Testing](../contract-testing/index.md), [Integration Testing](../integration-testing/index.md).

## Источники

- [Gerard Meszaros: Test Double](http://xunitpatterns.com/Test%20Double.html)
- [Martin Fowler: Mocks Aren't Stubs](https://martinfowler.com/articles/mocksArentStubs.html)
- [Martin Fowler: TestDouble](https://martinfowler.com/bliki/TestDouble.html)
- Steve Freeman, Nat Pryce. Growing Object-Oriented Software, Guided by Tests — «Only mock types that you own»
- [Google Testing Blog: Don't Mock Types You Don't Own](https://testing.googleblog.com/2020/07/testing-on-toilet-dont-mock-types-you.html)
- [PHPUnit 13 Manual: Test Doubles](https://docs.phpunit.de/en/13.0/test-doubles.html)
- [Laravel 13.x: Mocking](https://laravel.com/docs/13.x/mocking), [Events](https://laravel.com/docs/13.x/events#testing),
  [HTTP Client](https://laravel.com/docs/13.x/http-client#testing), [Queues](https://laravel.com/docs/13.x/queues#testing)
