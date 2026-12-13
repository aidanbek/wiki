# Unit Testing

Unit-тест проверяет небольшой фрагмент поведения быстро и в изоляции от других тестов. Спорным в этом определении
является всё: что такое «фрагмент» и от чего именно «изоляция». От ответа зависит, что подменять дублёрами и
переживут ли тесты рефакторинг. Инструменты стека — PHPUnit и Pest в [PHP Testing](../php-testing/index.md), пакет
`testing` в [Go](../../languages/go/testing-and-profiling/index.md).

## Что такое unit: класс или поведение

| | Классическая школа (Детройт) | Лондонская школа (мокисты) |
| --- | --- | --- |
| Unit | Единица поведения; может охватывать несколько классов | Класс |
| Изоляция | Тестов друг от друга | Класса от всех его зависимостей |
| Что подменяют | Только общие и медленные зависимости: БД, сеть, время, файловая система | Все изменяемые зависимости класса |
| Способ проверки | Результат и состояние | Взаимодействия |
| Сильная сторона | Тесты не знают о структуре кода и переживают рефакторинг | Точная локализация падения, дизайн от интерфейсов |
| Слабая сторона | Падение одного класса роняет несколько тестов | Тесты повторяют реализацию; много моков |

Практический выбор для прикладного кода — классическая школа: тест формулируется как поведение («заказ нельзя
отменить после отгрузки»), вызывает публичный вход модуля и проверяет результат; внутренние классы участвуют
настоящими. Лондонский стиль оправдан на границах, где исходящий вызов и есть результат (платёж, публикация
события), — подробнее в [mocking](../mocking/index.md).

Следствие для структуры: соответствие «один класс — один тестовый класс» не обязательно. Тесты группируют по
поведению; класс, выделенный при рефакторинге, не обязан получать собственный тест, если его покрывают тесты
поведения.

## Свойства хорошего теста

Четыре свойства по Владимиру Хорикову; первые три нельзя выкрутить на максимум одновременно:

| Свойство | Что значит | Что его разрушает |
| --- | --- | --- |
| Защита от регрессий | Тест падает, когда поведение сломано | Тесты без проверок, тривиальный код под тестом |
| Устойчивость к рефакторингу | Тест не падает, когда поведение не менялось | Проверка реализации: моки соседей, приватные детали |
| Быстрая обратная связь | Тест выполняется за миллисекунды | БД, сеть, `sleep` |
| Поддерживаемость | Тест легко прочитать и запустить | Большая подготовка, общие фикстуры, логика в тесте |

Unit-тесты жертвуют частью защиты от регрессий ради скорости, сквозные — наоборот. Устойчивостью к рефакторингу
жертвовать нельзя ни на каком уровне: ложные падения отучают доверять набору.

Дополнительные требования: детерминизм (нет зависимости от часов, случайности, порядка запуска), независимость
тестов друг от друга, одна причина для падения.

## Структура и имена

Три блока — подготовка, действие, проверка (AAA). Действие — одна строка; если их несколько, у модуля неудобный
интерфейс или тест проверяет два поведения. «Один assert на тест» понимают как «одна проверяемая мысль»: несколько
ассертов об одном результате допустимы.

Имя теста — утверждение о поведении на языке предметной области, без имён методов:
`cancelled_order_releases_reserved_stock`, а не `test_cancel_calls_release`.

```php
<?php

declare(strict_types=1);

use App\Orders\Order;
use App\Orders\OrderStatus;
use App\Orders\TransitionNotAllowed;

it('releases reserved stock when a paid order is cancelled', function () {
    $order = Order::place(items: [['offer_id' => 501, 'quantity' => 2]])->markPaid();

    $order->cancel(reason: 'customer request');

    expect($order->status())->toBe(OrderStatus::Cancelled)
        ->and($order->releasedItems())->toBe([['offer_id' => 501, 'quantity' => 2]]);
});

it('cannot be cancelled after shipment', function () {
    $order = Order::place(items: [['offer_id' => 501, 'quantity' => 1]])->markPaid()->markShipped();

    expect(fn () => $order->cancel(reason: 'customer request'))->toThrow(TransitionNotAllowed::class);
});

it('allows only documented transitions', function (OrderStatus $from, OrderStatus $to, bool $allowed) {
    expect($from->canTransitionTo($to))->toBe($allowed);
})->with([
    'new to paid' => [OrderStatus::New, OrderStatus::Paid, true],
    'paid to shipped' => [OrderStatus::Paid, OrderStatus::Shipped, true],
    'shipped to cancelled' => [OrderStatus::Shipped, OrderStatus::Cancelled, false],
    'cancelled to paid' => [OrderStatus::Cancelled, OrderStatus::Paid, false],
]);
```

То же в Go — табличный тест с `testify`: `require` останавливает тест при провале, `assert` продолжает.

```go
package orders_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"example.com/shop/orders"
)

func TestCancel(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name    string
		status  orders.Status
		wantErr error
	}{
		{name: "paid order", status: orders.Paid, wantErr: nil},
		{name: "shipped order", status: orders.Shipped, wantErr: orders.ErrTransitionNotAllowed},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()

			order := orders.New(orders.Item{OfferID: 501, Quantity: 2}).WithStatus(tt.status)

			err := order.Cancel("customer request")

			if tt.wantErr != nil {
				require.ErrorIs(t, err, tt.wantErr)
				return
			}
			require.NoError(t, err)
			assert.Equal(t, orders.Cancelled, order.Status())
			assert.Len(t, order.ReleasedItems(), 1)
		})
	}
}
```

`testify` — самая распространённая библиотека ассертов для Go: пакеты `assert`, `require`, `mock`, `suite`.
Стандартной библиотеки достаточно и без неё; `testify` убирает шаблонные `if got != want`.

## Что покрывать unit-тестами

Код раскладывают по двум осям — сложность или значимость для предметной области и число зависимостей:

| | Мало зависимостей | Много зависимостей |
| --- | --- | --- |
| Сложная или значимая логика | Доменная модель и алгоритмы — unit-тесты, максимум отдачи | Переусложнённый код — разделить на логику и оркестрацию |
| Простая логика | Тривиальный код — не тестировать | Контроллеры, обработчики, оркестрация — feature-тесты |

Для Laravel-сервиса это означает: расчёты, правила переходов, разбор и нормализация входных данных, политики
выносят в классы без фреймворка и покрывают unit-тестами; контроллеры, команды, задачи очереди и запросы к БД
проверяют [интеграционно](../integration-testing/index.md). Unit-тест контроллера с моками запроса, репозитория и
диспетчера — худшее из двух миров.

Трудность написания теста — сигнал о дизайне: скрытые зависимости (`new` внутри метода, фасады в доменном классе,
статическое состояние, обращение к часам) мешают и тесту, и повторному использованию.

## Покрытие

Покрытие — вторичная метрика. Оно показывает, какой код тестами не выполняется вовсе, и ничего не говорит о том,
проверено ли поведение выполненного.

| Вид | Что считает | Чем измерить в PHP |
| --- | --- | --- |
| Line coverage | Строка выполнилась хотя бы раз | Xdebug, PCOV |
| Branch coverage | Каждая ветвь условия прошла в обе стороны | Xdebug (`--path-coverage`) |
| Path coverage | Каждая комбинация ветвей | Xdebug (`--path-coverage`) |

```php
public function shippingCost(int $total, bool $express): int
{
    $cost = $total >= 30000 ? 0 : 1500;

    return $express ? $cost + 2000 : $cost;
}
```

Один тест `shippingCost(40000, true)` даёт 100% строк, оставляя непроверенными платную доставку и обычный тариф.
Branch coverage покажет две непройденные ветви; тест без ассертов даст те же проценты в любом виде покрытия.

Как пользоваться:

- Читать отчёт как карту непокрытого: непокрытый критичный код — проблема, покрытый — ещё не проверенный.
- Порог в CI — защита от регресса («не ниже текущего»), а не цель. Целевой процент, спущенный как норматив,
  исполняется тестами без проверок.
- 100% не цель: последние проценты — тривиальный код и недостижимые ветки.
- Качество проверок измеряет [мутационное тестирование](../mutation-testing/index.md).

## Изоляция процессов в PHPUnit

Тесты одного процесса делят глобальное состояние: константы, статические свойства, загруженные классы, настройки
`ini`. Код, который это состояние меняет необратимо (`define()`, заголовки, регистрация автозагрузчика, проверка
`class_exists`), тестируют в отдельном процессе:

```php
<?php

declare(strict_types=1);

namespace Tests\Unit\Legacy;

use App\Legacy\PriceListBootstrap;
use PHPUnit\Framework\Attributes\PreserveGlobalState;
use PHPUnit\Framework\Attributes\RunInSeparateProcess;
use PHPUnit\Framework\TestCase;

final class PriceListBootstrapTest extends TestCase
{
    #[RunInSeparateProcess]
    #[PreserveGlobalState(false)]
    public function test_it_defines_import_constants_once(): void
    {
        PriceListBootstrap::boot();

        $this->assertTrue(defined('PRICE_IMPORT_CHUNK'));
    }
}
```

| Атрибут | Область |
| --- | --- |
| `#[RunInSeparateProcess]` | Один тестовый метод в своём процессе |
| `#[RunTestsInSeparateProcesses]` | Каждый тест класса в своём процессе |
| `#[RunClassInSeparateProcess]` | Все тесты класса в одном отдельном процессе |
| `#[PreserveGlobalState(false)]` | Не передавать глобальное состояние родителя в дочерний процесс |
| `#[BackupGlobals]`, `#[BackupStaticProperties]` | Сохранить и восстановить глобальные переменные и статические свойства без нового процесса |

Отдельный процесс стоит запуска интерпретатора на каждый тест, поэтому это средство для отдельных тестов
унаследованного кода, а не режим по умолчанию. Потребность в нём — повод убрать глобальное состояние из кода.

## Детерминизм

- Время передают как зависимость (`ClockInterface` из PSR-20) или замораживают: `travelTo()`, `freezeTime()`.
- Случайность и идентификаторы — через подменяемый генератор; в Laravel — `Str::createUuidsUsing()` и аналоги.
- Никаких `sleep()`, сети, файлов вне временного каталога.
- Порядок тестов не важен: проверяется запуском в случайном порядке (`--order-by=random` в PHPUnit,
  `-shuffle=on` в `go test`).

## Типичные ошибки

- Тест на каждый метод каждого класса с моками всех соседей.
- Проверка приватных методов через рефлексию.
- Логика в тесте: циклы, условия, вычисление ожидаемого значения тем же алгоритмом, что и в коде.
- Общая подготовка в `setUp()`, из-за которой не видно, от чего зависит конкретный тест.
- Проверка «не упало» без ассерта результата.
- Имя теста пересказывает реализацию.
- Процент покрытия как цель.
- Unit-тесты на код, вся суть которого — SQL или HTTP.

## Чек-лист

- Тест проверяет поведение через публичный вход и называется утверждением о нём.
- Подменены только медленные и недетерминированные зависимости.
- Подготовка видна в самом тесте; действие — одна строка.
- Граничные случаи заданы таблицей (data provider, dataset, table-driven).
- Набор проходит в случайном порядке и параллельно.
- Покрытие используется как карта непокрытого; на критичных модулях стоит порог mutation score.

## См. также

- [Mocking](../mocking/index.md), [Test Strategies](../test-strategies/index.md), [TDD](../tdd/index.md),
  [Property-Based Testing](../property-based/index.md), [Тестовые данные](../test-data/index.md).
- [PHP Testing](../php-testing/index.md) — data providers, datasets, дублёры, запуск.
- [Testing and Profiling в Go](../../languages/go/testing-and-profiling/index.md) — `testing`, table-driven, `-race`.

## Источники

- Vladimir Khorikov. Unit Testing Principles, Practices, and Patterns. Manning, 2020
- Kent Beck. Test-Driven Development: By Example. Addison-Wesley, 2002
- [Martin Fowler: UnitTest](https://martinfowler.com/bliki/UnitTest.html)
- [Martin Fowler: TestCoverage](https://martinfowler.com/bliki/TestCoverage.html)
- [PHPUnit 13 Manual: Attributes](https://docs.phpunit.de/en/13.0/attributes.html)
- [PHPUnit 13 Manual: Code Coverage](https://docs.phpunit.de/en/13.0/code-coverage.html)
- [stretchr/testify](https://github.com/stretchr/testify)
