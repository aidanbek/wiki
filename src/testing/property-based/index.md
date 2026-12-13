# Property-Based Testing

Тест на примерах утверждает: «для входа X результат Y». Property-based тест утверждает: «для любого входа из
описанного множества выполняется свойство P» — а библиотека сама генерирует сотни входов, ищет контрпример и
уменьшает его до минимального. Метод находит случаи, которые автор не догадался перечислить: пустые коллекции,
нули, границы типов, повторяющиеся элементы, юникод. Его главная трудность — формулировка свойств; ей посвящена
большая часть страницы.

Сверено с документацией Go 1.27 (`testing/quick`, фаззинг), `pgregory.net/rapid` 1.3 и README Eris (декабрь 2026).
Код на странице не запускался.

## Из чего состоит тест

| Часть | Роль |
| --- | --- |
| Генератор | Описывает множество входов: «целое от 0 до 10⁸», «непустой список весов», «строка по регулярному выражению» |
| Свойство | Функция от сгенерированных значений, которая падает, если утверждение нарушено |
| Прогон | Библиотека вызывает свойство N раз (обычно 100) с разными значениями |
| Shrinking | После падения библиотека упрощает вход, пока свойство ещё нарушается |
| Seed | Число, по которому прогон воспроизводится |

Shrinking превращает контрпример вида «список из 73 чисел» в `[0, 1]`: по минимальному случаю причина обычно видна
сразу. Библиотеки без shrinking (например, `testing/quick`) оставляют разбор автору.

## Какие свойства искать

| Шаблон | Формулировка | Пример из backend |
| --- | --- | --- |
| Round-trip | `decode(encode(x)) == x` | Сериализация события шины, DTO ↔ JSON, шифрование, курсор пагинации |
| Идемпотентность | `f(f(x)) == f(x)` | Нормализация артикула, телефона, slug; повторная обработка сообщения |
| Инвариант | После операции условие сохраняется | Сумма долей равна целому; остаток не отрицателен; скидка не больше цены |
| Эталон (oracle) | Быстрая реализация совпадает с простой | Оптимизированный расчёт против наивного; новый код против старого |
| Модель | Система ведёт себя как простая модель в памяти | Кэш против `map`, репозиторий против массива |
| Метаморфное | Известно, как меняется результат при изменении входа | Фильтр поиска не увеличивает выдачу; сортировка не зависит от порядка входа |
| Симметрия | Порядок операций не важен | Применение независимых купонов; объединение корзин |
| Не падает | Для любого входа нет исключения, кроме объявленных | Парсер прайс-листа, валидатор запроса |

Практический способ найти свойство: взять существующий тест на примерах и спросить, что в нём останется верным, если
заменить конкретные числа произвольными. «Корзина из трёх товаров по 100 стоит 300» обобщается до «сумма корзины
равна сумме позиций», «добавление товара не уменьшает сумму», «порядок добавления не влияет на итог».

Слабое свойство хуже отсутствия теста: `assert(total >= 0)` на расчёте скидки проходит и при полностью неверной
формуле. Признак слабости — свойство переживает мутации кода (см. [Mutation Testing](../mutation-testing/index.md)).
Обратная ошибка — свойство, повторяющее реализацию: ожидаемое значение вычислено тем же алгоритмом.

## Go

### `testing/quick`

Пакет стандартной библиотеки, заморожен (новых возможностей не принимает), shrinking не делает. Годится для простых
свойств над встроенными типами без внешних зависимостей.

```go
package slug_test

import (
	"testing"
	"testing/quick"

	"example.com/shop/internal/slug"
)

func TestNormalizeIsIdempotent(t *testing.T) {
	property := func(s string) bool {
		once := slug.Normalize(s)
		return slug.Normalize(once) == once
	}

	if err := quick.Check(property, &quick.Config{MaxCount: 1000}); err != nil {
		t.Error(err)
	}
}
```

`quick.Check` принимает функцию, возвращающую `bool`, и генерирует аргументы по их типам; по умолчанию 100 итераций
(флаг `-quickchecks`). `quick.CheckEqual(f, g, nil)` сравнивает две реализации на одинаковых входах — готовый шаблон
«эталон». Свои типы подключаются через интерфейс `quick.Generator`.

### rapid

`pgregory.net/rapid` — библиотека с явными генераторами, автоматическим shrinking и тестами на модели состояния.

```go
package money_test

import (
	"testing"

	"pgregory.net/rapid"

	"example.com/shop/internal/money"
)

func TestAllocatePreservesTotal(t *testing.T) {
	rapid.Check(t, func(t *rapid.T) {
		total := rapid.Int64Range(0, 100_000_000).Draw(t, "total")
		weights := rapid.SliceOfN(rapid.IntRange(1, 100), 1, 20).Draw(t, "weights")

		parts := money.Allocate(total, weights)

		if len(parts) != len(weights) {
			t.Fatalf("got %d parts for %d weights", len(parts), len(weights))
		}

		var sum int64
		for _, p := range parts {
			if p < 0 {
				t.Fatalf("negative part %d", p)
			}
			sum += p
		}
		if sum != total {
			t.Fatalf("sum of parts %d != total %d", sum, total)
		}
	})
}
```

Свойство ловит классическую ошибку распределения суммы по долям: потерянную копейку при округлении. Метка в `Draw`
(`"total"`, `"weights"`) попадает в отчёт о падении рядом с минимальным значением.

Основные генераторы:

| Генератор | Что даёт |
| --- | --- |
| `rapid.IntRange(min, max)`, `rapid.Int64Range` | Целые в диапазоне; границы пробуются чаще |
| `rapid.String()`, `rapid.StringMatching(expr)` | Строки; по регулярному выражению |
| `rapid.SliceOf(g)`, `rapid.SliceOfN(g, min, max)` | Срезы |
| `rapid.SampledFrom(slice)` | Один из перечисленных вариантов: статусы, валюты |
| `rapid.OneOf(g1, g2)` | Объединение генераторов |
| `rapid.Map(g, fn)` | Преобразование значения |
| `g.Filter(fn)` | Отбрасывание неподходящих; при редком условии замедляет генерацию |
| `rapid.Custom(func(t *rapid.T) V)` | Составной генератор доменного объекта |

Генератор доменного объекта строят из валидных частей через `Custom`, а не фильтруют случайный мусор:

```go
func genOrderLine() *rapid.Generator[order.Line] {
	return rapid.Custom(func(t *rapid.T) order.Line {
		return order.Line{
			SKU:        rapid.StringMatching(`[A-Z]{3}-[0-9]{4}`).Draw(t, "sku"),
			Quantity:   rapid.IntRange(1, 50).Draw(t, "quantity"),
			PriceMinor: rapid.Int64Range(1, 5_000_000).Draw(t, "price"),
		}
	})
}
```

### Тест на модели состояния

Для кода с состоянием свойство формулируют над последовательностью операций: библиотека выбирает случайные действия,
после каждого проверяется инвариант, при падении последовательность сокращается до минимальной.

```go
func TestStockNeverGoesNegative(t *testing.T) {
	rapid.Check(t, func(t *rapid.T) {
		initial := rapid.IntRange(0, 100).Draw(t, "initial")
		stock := inventory.NewStock(initial)
		reserved := map[string]int{}

		t.Repeat(map[string]func(*rapid.T){
			"reserve": func(t *rapid.T) {
				orderID := rapid.StringMatching(`order-[0-9]{2}`).Draw(t, "orderID")
				qty := rapid.IntRange(1, 10).Draw(t, "qty")
				if err := stock.Reserve(orderID, qty); err == nil {
					reserved[orderID] += qty
				}
			},
			"release": func(t *rapid.T) {
				orderID := rapid.StringMatching(`order-[0-9]{2}`).Draw(t, "orderID")
				stock.Release(orderID)
				delete(reserved, orderID)
			},
			"": func(t *rapid.T) {
				sum := 0
				for _, qty := range reserved {
					sum += qty
				}
				if stock.Available() != initial-sum {
					t.Fatalf("available %d, model expects %d", stock.Available(), initial-sum)
				}
				if stock.Available() < 0 {
					t.Fatalf("negative stock %d", stock.Available())
				}
			},
		})
	})
}
```

Действие с пустым ключом выполняется после каждого шага и проверяет инвариант. `reserved` — модель: простая структура,
которая заведомо правильна. Такой тест находит ошибки в последовательностях («резерв, повторный резерв того же
заказа, отмена»), которые в тестах на примерах перечисляют редко.

### Запуск и воспроизведение

```shell
go test -run '^TestAllocatePreservesTotal$' ./internal/money/
go test -rapid.checks=10000 ./internal/money/
```

- По умолчанию 100 проверок; `-rapid.checks` меняет число. У каждого флага `-rapid.*` есть переменная окружения
  `RAPID_*`; полный список — `go test -args -h`.
- Минимизированный падающий случай rapid сохраняет в файл и перезапускает при следующих прогонах; файл коммитят
  вместе с исправлением как регрессионный случай.
- В MR оставляют 100 проверок, в ночном конвейере увеличивают на два порядка.

### Родство с фаззингом

Свойство — тот же fuzz target: функция, падающая на плохом входе. Разница в источнике входов:

| | Property-based | Coverage-guided фаззинг |
| --- | --- | --- |
| Входы | Структурированные генераторы | Мутации байтов, направляемые покрытием |
| Длительность | Сотни итераций, секунды | Миллионы итераций, минуты и часы |
| Сильная сторона | Доменные объекты и инварианты | Парсеры и декодеры, глубокие ветки |
| Минимизация | Shrinking по структуре генератора | Минимизация байтов |

`rapid.MakeFuzz(prop)` превращает свойство в функцию для `f.Fuzz`. Если вынести тело `rapid.Check` в именованную
функцию `allocateProperty(t *rapid.T)`, одно и то же свойство работает и как быстрый тест, и как цель для
`go test -fuzz` (см. [Fuzzing](../fuzzing/index.md)).

```go
func FuzzAllocate(f *testing.F) {
	f.Fuzz(rapid.MakeFuzz(allocateProperty))
}
```

## PHP

Встроенной поддержки в PHPUnit и Pest нет: data providers и datasets — это перечисление примеров, без генерации и
shrinking. Библиотека для PHPUnit — Eris (порт QuickCheck); по README поддерживает PHP 8.1–8.6 и PHPUnit 10–13.

```php
<?php

declare(strict_types=1);

namespace Tests\Unit\Domain;

use App\Domain\Catalog\Sku;
use App\Domain\Money\Money;
use Eris\Generators;
use Eris\TestTrait;
use PHPUnit\Framework\TestCase;

final class MoneyAllocationPropertyTest extends TestCase
{
    use TestTrait;

    public function test_allocation_preserves_total(): void
    {
        $this
            ->forAll(
                Generators::choose(0, 100_000_000),
                Generators::vector(5, Generators::choose(1, 100)),
            )
            ->then(function (int $total, array $weights): void {
                $parts = Money::ofMinor($total)->allocate(...$weights);

                self::assertCount(5, $parts);
                self::assertSame($total, array_sum(array_map(fn (Money $m): int => $m->minor, $parts)));
            });
    }

    public function test_sku_normalization_is_idempotent(): void
    {
        $this
            ->forAll(Generators::string())
            ->then(function (string $raw): void {
                $once = Sku::normalize($raw);

                self::assertSame($once, Sku::normalize($once));
            });
    }
}
```

`forAll()` принимает генераторы, `then()` — свойство с обычными ассертами PHPUnit. При падении Eris уменьшает вход и
печатает минимальный контрпример. Трейт работает и в тестах Pest, если подключить его через `uses()`.

Если тянуть библиотеку не хочется, часть пользы даёт data provider на генераторе с фиксированным seed. Shrinking
здесь нет, поэтому seed и вход обязаны быть в сообщении об ошибке:

```php
<?php

declare(strict_types=1);

namespace Tests\Unit\Domain;

use App\Domain\Money\Money;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use Random\Engine\Mt19937;
use Random\Randomizer;

final class MoneyAllocationRandomTest extends TestCase
{
    /**
     * @return iterable<string, array{int, list<int>}>
     */
    public static function randomAllocations(): iterable
    {
        $seed = (int) (getenv('TEST_SEED') ?: 20261213);
        $random = new Randomizer(new Mt19937($seed));

        yield 'zero total' => [0, [1, 1, 1]];
        yield 'one minor unit' => [1, [1, 1, 1]];

        for ($i = 0; $i < 200; $i++) {
            $weights = [];
            for ($j = 0, $n = $random->getInt(1, 10); $j < $n; $j++) {
                $weights[] = $random->getInt(1, 100);
            }

            yield "seed {$seed} case {$i}" => [$random->getInt(0, 100_000_000), $weights];
        }
    }

    /**
     * @param list<int> $weights
     */
    #[DataProvider('randomAllocations')]
    public function test_allocation_preserves_total(int $total, array $weights): void
    {
        $parts = Money::ofMinor($total)->allocate(...$weights);

        self::assertSame($total, array_sum(array_map(fn (Money $m): int => $m->minor, $parts)));
    }
}
```

Граничные случаи (ноль, единица) добавлены явно: равномерный генератор попадает в них редко, а библиотеки
property-based тестирования пробуют границы намеренно.

## Генераторы: практические правила

- **Строить валидное, а не фильтровать.** `Filter`/`suchThat` с условием, которое проходит один вход из тысячи,
  замедляет тест или обрывает его по лимиту отбрасываний.
- **Диапазоны из предметной области.** Цена от 1 до 5 000 000 тиынов полезнее, чем весь `int64`: переполнение — тоже
  свойство, но отдельное.
- **Границы включены.** Ноль, пустая коллекция, один элемент, максимум диапазона, повторяющиеся значения.
- **Невалидные входы — отдельным свойством.** «Для любого невалидного входа — `ValidationException`, а не 500».
- **Генераторы доменных объектов переиспользуют.** Они лежат рядом с builder'ами (см.
  [тестовые данные](../test-data/index.md)).

## Где применять

| Код | Отдача |
| --- | --- |
| Деньги: распределение, округление, скидки, комиссии | Высокая |
| Нормализация и парсинг: артикулы, телефоны, прайс-листы | Высокая |
| Сериализация и версии форматов | Высокая (round-trip) |
| Алгоритмы: сортировка выдачи, пагинация курсором, слияние | Высокая |
| Агрегаты с переходами состояний | Средняя–высокая (модель состояния) |
| CRUD, контроллеры, склейка сервисов | Низкая |

Тесты на примерах при этом остаются: они документируют конкретные случаи из требований и читаются без усилий.
Свойства дополняют их там, где пространство входов велико.

## Типичные ошибки

- Свойство слишком слабое (`result != nil`) или повторяет реализацию.
- Seed не попадает в лог CI: падение нельзя воспроизвести, тест объявляют нестабильным (см.
  [flaky-тесты](../flaky-tests/index.md)).
- Найденный контрпример починили, но не закрепили регрессионным тестом на примере.
- Свойство ходит в базу или сеть: сто итераций по 200 мс превращают тест в медленный.
- Генератор выдаёт только «красивые» данные: ASCII-строки, положительные числа, непустые списки.
- Фильтрация вместо конструирования валидных значений.

## Чек-лист

- Для кода с расчётами и преобразованиями записаны свойства из таблицы шаблонов.
- Генераторы покрывают границы и строят валидные доменные объекты.
- Seed и минимальный контрпример видны в выводе упавшего теста.
- Каждый найденный контрпример добавлен как обычный тест на примере.
- Свойства выполняются в памяти и укладываются в бюджет unit-набора.
- Число итераций увеличено в ночном прогоне.

## См. также

- [Fuzzing](../fuzzing/index.md) — тот же принцип на уровне байтов и покрытия.
- [Unit Testing](../unit-testing/index.md), [Mutation Testing](../mutation-testing/index.md),
  [Тестовые данные](../test-data/index.md), [Flaky-тесты](../flaky-tests/index.md).
- [Testing and Profiling в Go](../../languages/go/testing-and-profiling/index.md) — table-driven тесты и фаззинг.
- [PHP Testing](../php-testing/index.md) — data providers и datasets.

## Источники

- [Go: testing/quick](https://pkg.go.dev/testing/quick)
- [pgregory.net/rapid](https://pkg.go.dev/pgregory.net/rapid)
- [Eris: property-based testing for PHP](https://github.com/giorgiosironi/eris) и
  [документация](https://eris.readthedocs.io/)
- [PHP Manual: Random\Randomizer](https://www.php.net/manual/en/class.random-randomizer.php)
- [Scott Wlaschin: Choosing properties for property-based testing](https://fsharpforfunandprofit.com/posts/property-based-testing-2/)
- [John Hughes: How to Specify It! A Guide to Writing Properties of Pure Functions](https://research.chalmers.se/publication/517894/file/517894_Fulltext.pdf)
- [Hypothesis: What is property-based testing?](https://hypothesis.works/articles/what-is-property-based-testing/)
