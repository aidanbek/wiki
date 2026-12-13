# BDD (Behavior-Driven Development)

BDD — практика, в которой требования уточняются на конкретных примерах до начала разработки, а эти примеры затем
становятся автоматическими приёмочными тестами. Ценность создаётся на первом шаге: аналитик, разработчик и
тестировщик разбирают правило на примерах и находят расхождения в понимании до написания кода. Gherkin и Behat —
способ записать и исполнить результат этого разговора; без разговора остаётся дорогой формат записи тестов.

Сверено с документацией Behat (Quick Start) (декабрь 2026). Код на странице не запускался.

## Три практики

| Практика | Что происходит | Результат |
| --- | --- | --- |
| Discovery | Короткая встреча «трёх амиго» по задаче: правила, примеры, вопросы (example mapping) | Список правил и примеров; открытые вопросы к бизнесу |
| Formulation | Примеры записываются сценариями на языке предметной области | Сценарии, которые читает и подтверждает заказчик |
| Automation | Сценарии привязываются к коду и запускаются в конвейере | Приёмочные тесты и документация, которая не устаревает |

Example mapping на одну историю: карточка истории, под ней правила, под каждым правилом примеры, отдельно вопросы.
Если вопросов больше, чем примеров, задача не готова к разработке — и это полезный результат получаса.

## Gherkin

```gherkin
# language: ru
Функция: Бесплатная доставка
  Покупатель получает бесплатную доставку, когда сумма корзины достигает порога города.

  Предыстория:
    Допустим порог бесплатной доставки в городе "Алматы" равен 20000 тенге

  Сценарий: Корзина ровно на пороге
    Допустим покупатель из города "Алматы" положил в корзину товары на 20000 тенге
    Когда он запрашивает стоимость доставки
    Тогда доставка бесплатная

  Структура сценария: Крупногабаритные товары не учитываются в пороге
    Допустим покупатель из города "Алматы" положил в корзину товары на <обычные> тенге
    И крупногабаритные товары на <крупные> тенге
    Когда он запрашивает стоимость доставки
    Тогда доставка <результат>

    Примеры:
      | обычные | крупные | результат  |
      | 20000   | 0       | бесплатная |
      | 15000   | 10000   | платная    |
      | 20000   | 50000   | бесплатная |
```

Сценарий описывает правило, а не интерфейс. Тот же пример в императивном стиле выглядит так и ценности не имеет:

```gherkin
Сценарий: Доставка
  Допустим я открываю страницу "/login"
  И я ввожу "buyer@example.kz" в поле "email"
  И я нажимаю кнопку "Войти"
  И я нажимаю кнопку "В корзину" у товара "OC-90"
  И я перехожу на страницу "/cart"
  Тогда я вижу текст "Доставка: 0 ₸"
```

Признаки хорошего сценария: одно правило на сценарий; слова из языка предметной области; нет селекторов, URL и
названий кнопок; три–пять шагов; изменение вёрстки его не ломает.

## Behat

Behat — реализация Cucumber для PHP. Сценарии лежат в `features/`, шаги реализуются в классах-контекстах
(по умолчанию `features/bootstrap/FeatureContext.php`). В Behat 4 шаги объявляются атрибутами PHP; docblock-аннотации
удалены.

```shell
composer require --dev behat/behat
vendor/bin/behat --init
vendor/bin/behat --dry-run --append-snippets
vendor/bin/behat
```

```php
<?php

declare(strict_types=1);

use App\Domain\Delivery\CityThresholds;
use App\Domain\Delivery\DeliveryQuote;
use App\Domain\Delivery\DeliveryQuoteService;
use Behat\Behat\Context\Context;
use Behat\Step\Given;
use Behat\Step\Then;
use Behat\Step\When;
use PHPUnit\Framework\Assert;
use Tests\Support\Builders\CartBuilder;

final class DeliveryContext implements Context
{
    private CartBuilder $cart;
    private ?DeliveryQuote $quote = null;

    public function __construct(
        private readonly CityThresholds $thresholds,
        private readonly DeliveryQuoteService $quotes,
    ) {
        $this->cart = CartBuilder::aCart();
    }

    #[Given('порог бесплатной доставки в городе :city равен :amount тенге')]
    public function thresholdIs(string $city, int $amount): void
    {
        $this->thresholds->set($city, $amount * 100);
    }

    #[Given('покупатель из города :city положил в корзину товары на :amount тенге')]
    public function buyerHasRegularItems(string $city, int $amount): void
    {
        $this->cart = $this->cart->inCity($city)->withRegularItems($amount * 100);
    }

    #[Given('крупногабаритные товары на :amount тенге')]
    public function buyerHasBulkyItems(int $amount): void
    {
        $this->cart = $this->cart->withBulkyItems($amount * 100);
    }

    #[When('он запрашивает стоимость доставки')]
    public function buyerRequestsQuote(): void
    {
        $this->quote = $this->quotes->quote($this->cart->build());
    }

    #[Then('доставка бесплатная')]
    public function deliveryIsFree(): void
    {
        Assert::assertSame(0, $this->quote?->costMinor);
    }

    #[Then('доставка платная')]
    public function deliveryIsPaid(): void
    {
        Assert::assertGreaterThan(0, $this->quote?->costMinor);
    }
}
```

`--dry-run --append-snippets` дописывает в контекст заготовки для шагов, которым не нашлось реализации. Контекст в
примере вызывает доменный сервис напрямую, минуя HTTP и браузер; зависимости в конструктор контекста передаются
через конфигурацию набора (для Laravel — расширением, которое поднимает контейнер приложения).

### К какому слою привязывать шаги

| Слой | Скорость | Что проверяет | Когда |
| --- | --- | --- | --- |
| Домен (сервисы, агрегаты) | Миллисекунды | Бизнес-правила | По умолчанию: правил много, они меняются |
| HTTP API | Десятки–сотни миллисекунд | Правило плюс маршрут, валидация, авторизация | Несколько сценариев на функцию |
| Браузер | Секунды | Путь пользователя целиком | Единицы; обычно это уже [E2E](../e2e-testing/index.md) без Gherkin |

Одни и те же сценарии можно исполнять на разных слоях разными наборами контекстов. Привязка всех сценариев к
браузеру — самая частая причина, по которой BDD-наборы становятся медленными и нестабильными.

## Без Gherkin: Pest и PHPUnit

Если сценарии читают только разработчики, структуру Given-When-Then сохраняют в обычных тестах, без промежуточного
слоя шагов. В Pest это `describe()` и `it()` с именами-утверждениями и datasets вместо таблиц примеров:

```php
<?php

declare(strict_types=1);

use App\Domain\Delivery\DeliveryQuoteService;
use Tests\Support\Builders\CartBuilder;

describe('free delivery in Almaty with a 20 000 KZT threshold', function (): void {
    beforeEach(function (): void {
        $this->quotes = app(DeliveryQuoteService::class);
    });

    it('ignores bulky items when checking the threshold', function (int $regular, int $bulky, bool $free): void {
        $cart = CartBuilder::aCart()
            ->inCity('Алматы')
            ->withRegularItems($regular * 100)
            ->withBulkyItems($bulky * 100)
            ->build();

        $quote = $this->quotes->quote($cart);

        expect($quote->costMinor === 0)->toBe($free);
    })->with([
        'exactly at the threshold' => [20_000, 0, true],
        'bulky items do not count' => [15_000, 10_000, false],
        'regular items reach the threshold' => [20_000, 50_000, true],
    ]);
});
```

Таблица примеров сохранилась, лишний слой шагов с регулярными выражениями исчез. Обсуждение примеров с аналитиком
при этом никуда не девается: его результат записывают в задаче, а тест на него ссылается.

## Когда Gherkin не нужен

| Ситуация | Решение |
| --- | --- |
| Сценарии пишут и читают только разработчики | Обычные тесты с хорошими именами и datasets |
| Заказчик сценарии не читает и не подтверждает | То же: слой шагов оплачивается, а пользы от читаемости нет |
| Техническое поведение: ретраи, кэш, индексация | Unit и интеграционные тесты |
| Сквозные проверки UI | Playwright с Page Object (см. [E2E Testing](../e2e-testing/index.md)) |
| Контракт между сервисами | [Contract Testing](../contract-testing/index.md) |
| Сложные правила, которые бизнес формулирует и меняет сам: тарифы, комиссии, условия акций | Gherkin оправдан: сценарии — согласованная спецификация |

Критерий: кто-то вне команды разработки читает `.feature`-файлы и правит их формулировки. Если таких людей нет,
Gherkin — накладные расходы.

## Типичные ошибки

- BDD понимается как «тесты на Gherkin»; этап обсуждения примеров пропущен.
- Императивные сценарии с кликами и селекторами.
- Сценарии пишет один тестировщик после разработки — это автоматизация регрессии в неудобном формате.
- Все сценарии идут через браузер.
- Универсальные шаги вроде `я отправляю POST на "/api/..." с телом` — сценарий превращается в скрипт.
- Сотни шагов с пересекающимися формулировками; найти нужный труднее, чем написать новый.
- Один сценарий проверяет пять правил и падает неясно из-за какого.
- Состояние передаётся между сценариями.

## Чек-лист

- Примеры обсуждены с аналитиком и тестировщиком до начала разработки; вопросы закрыты.
- Сценарий описывает одно правило языком предметной области.
- Шаги привязаны к самому низкому слою, на котором правило проверяемо.
- `.feature`-файлы читает кто-то кроме разработчиков; иначе используется обычный тестовый фреймворк.
- Каждый сценарий независим и готовит свои данные.
- Словарь шагов небольшой и пересматривается.

## См. также

- [TDD](../tdd/index.md) — внутренний цикл под приёмочным сценарием.
- [Test Strategies](../test-strategies/index.md) — квадранты: тесты, обращённые к бизнесу.
- [E2E Testing](../e2e-testing/index.md), [Тестовые данные](../test-data/index.md),
  [PHP Testing](../php-testing/index.md).
- [Стратегическое проектирование DDD](../../fundamentals/app-architecture/ddd/strategic-design/index.md) —
  единый язык, на котором пишутся сценарии.

## Источники

- [Behat: Quick Start](https://docs.behat.org/en/latest/quick_start.html)
- [Behat: документация](https://docs.behat.org/en/latest/guides.html)
- [Cucumber: Gherkin Reference](https://cucumber.io/docs/gherkin/reference/)
- [Cucumber: BDD — Discovery, Formulation, Automation](https://cucumber.io/docs/bdd/)
- [Cucumber: Introducing Example Mapping](https://cucumber.io/blog/bdd/example-mapping-introduction/)
- [Dan North: Introducing BDD](https://dannorth.net/introducing-bdd/)
- [Pest: Writing Tests](https://pestphp.com/docs/writing-tests) и [Datasets](https://pestphp.com/docs/datasets)
