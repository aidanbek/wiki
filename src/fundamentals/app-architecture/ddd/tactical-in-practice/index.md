# Tactical DDD на практике

Как тактические паттерны складываются в работающий код: где проходит граница агрегата, что кладут в entity,
value object и сервисы, и как всё это живёт рядом с Active Record ORM. Определения самих паттернов — на
страницах [Aggregates](../aggregates/index.md) и [Entities & Value Objects](../entities-value-objects/index.md);
здесь — решения и пример. Тактические паттерны оправданы в core-поддомене (см.
[Strategic Design](../strategic-design/index.md)); в CRUD-части системы они только добавляют код.

## Aggregate: четыре правила

Эванс: объединить entities и value objects в агрегаты, выбрать корень, разрешить внешним объектам держать
ссылку только на корень, инварианты агрегата поручить корню; внутри границы правила согласованности
применять синхронно, между границами — асинхронно. Вон Вернон в «Effective Aggregate Design» разворачивает
это в правила:

1. Моделировать в границе только истинные инварианты. Инвариант — бизнес-правило, которое должно быть
   согласованным всегда, а не «когда-нибудь». Всё, что обязано измениться в той же транзакции, — внутри
   агрегата; остальное — снаружи.
2. Проектировать маленькие агрегаты. Большой агрегат («заказ со всеми отгрузками, платежами и историей»)
   означает загрузку лишнего и конфликты конкурентных изменений: два пользователя правят разные части и
   мешают друг другу.
3. Ссылаться на другие агрегаты по идентификатору, а не объектной ссылкой: `customerId`, а не `Customer`.
   Агрегат становится меньше, а соблазн изменить чужой агрегат «заодно» исчезает.
4. За границей — eventual consistency. Одна транзакция меняет один экземпляр агрегата (у Вернона это правило
   большого пальца и цель для большинства случаев); если команда над одним агрегатом требует выполнения
   правил в другом, это делают через событие.

Как решить, что внутри границы:

- Спросить эксперта, допустима ли задержка между изменением одного объекта и другого. Допустима (секунды,
  минуты) — это разные агрегаты и событие между ними.
- Вопрос Вернона «чья это работа?»: если согласованность данных обеспечивает тот, кто выполняет действие, —
  транзакционно; если другой пользователь или система — eventual consistency.
- Не доверять сценарию, который «требует» менять два агрегата сразу: чаще всего это подсказка, что граница
  проведена неверно или пропущено понятие.

Симптомы неверной границы: постоянные optimistic lock конфликты на одном корне (агрегат велик); сервис
приложения, сохраняющий три репозитория подряд (агрегаты малы или правило потеряно между ними); загрузка
сотен дочерних записей ради изменения одного поля.

## Entity, Value Object, сервисы, Repository, Factory

| Блок | Признак | Решение при сомнении |
|------|---------|----------------------|
| Entity | важна идентичность и жизненный цикл, атрибуты меняются | если два объекта с одинаковыми атрибутами надо различать — entity |
| Value Object | важны только атрибуты и логика; неизменяем, операции без побочных эффектов | по умолчанию выбирать его: деньги, период, адрес, строка заказа без собственного id |
| Domain Service | значимая доменная операция, не принадлежащая естественно ни одной entity или VO; называется в терминах ubiquitous language | расчёт цены по нескольким агрегатам, проверка уникальности |
| Application Service | сценарий использования: транзакция, загрузка агрегатов, вызов домена, сохранение, публикация событий | бизнес-правил не содержит; если в нём появился `if` про бизнес — правило утекло из модели |
| Repository | иллюзия коллекции агрегатов в памяти; только для корней, которым нужен прямой доступ | возвращает агрегат целиком, а не отдельные внутренние объекты |
| Factory | создание агрегата сложное или раскрывает внутреннюю структуру | создаёт агрегат целиком и с выполненными инвариантами; простой случай — именованный конструктор |

Различие сервисов на практике: domain service можно показать эксперту, и он узнает операцию («рассчитать
стоимость доставки»); application service описывает порядок технических шагов сценария («открыть транзакцию,
достать заказ, вызвать, сохранить»). Зависимости для агрегата (цены, курсы, чужие агрегаты) заранее достаёт
application service и передаёт в метод — агрегат в репозитории и сервисы сам не ходит.

Отчёты и списки через репозиторий агрегатов не строят: для чтения делают отдельные запросы (см.
[CQRS](../../cqrs/index.md)).

## Пример: агрегат Order на PHP 8

Требуется PHP 8.2+ (readonly-классы). Инварианты агрегата: строки можно менять только в черновике; сумма
заказа не превышает лимит; пустой заказ нельзя оформить. Покупатель — другой агрегат, поэтому в заказе только
`customerId`.

Value objects и события:

```php
<?php

declare(strict_types=1);

namespace Shop\Ordering\Domain;

use DomainException;
use InvalidArgumentException;

enum OrderStatus: string
{
    case Draft = 'draft';
    case Placed = 'placed';
    case Cancelled = 'cancelled';
}

final readonly class Money
{
    private function __construct(
        public int $amount,
        public string $currency,
    ) {
    }

    public static function of(int $amount, string $currency): self
    {
        if ($amount < 0) {
            throw new InvalidArgumentException('Money amount must not be negative');
        }

        return new self($amount, $currency);
    }

    public function add(self $other): self
    {
        $this->assertSameCurrency($other);

        return new self($this->amount + $other->amount, $this->currency);
    }

    public function multiply(int $factor): self
    {
        return self::of($this->amount * $factor, $this->currency);
    }

    public function isGreaterThan(self $other): bool
    {
        $this->assertSameCurrency($other);

        return $this->amount > $other->amount;
    }

    private function assertSameCurrency(self $other): void
    {
        if ($this->currency !== $other->currency) {
            throw new InvalidArgumentException('Currency mismatch');
        }
    }
}

final readonly class OrderLine
{
    public function __construct(
        public string $productId,
        public Money $unitPrice,
        public int $quantity,
    ) {
        if ($quantity < 1) {
            throw new InvalidArgumentException('Quantity must be positive');
        }
    }

    public function subtotal(): Money
    {
        return $this->unitPrice->multiply($this->quantity);
    }
}

final readonly class OrderPlaced
{
    public function __construct(
        public string $orderId,
        public string $customerId,
        public Money $total,
    ) {
    }
}
```

Корень агрегата и интерфейс репозитория (тот же файл и namespace):

```php
final class Order
{
    /** @var array<string, OrderLine> */
    private array $lines = [];

    /** @var list<object> */
    private array $events = [];

    private function __construct(
        public readonly string $id,
        public readonly string $customerId,
        private readonly Money $limit,
        private OrderStatus $status,
    ) {
    }

    public static function draft(string $id, string $customerId, Money $limit): self
    {
        return new self($id, $customerId, $limit, OrderStatus::Draft);
    }

    /** @param list<OrderLine> $lines */
    public static function restore(
        string $id,
        string $customerId,
        Money $limit,
        OrderStatus $status,
        array $lines,
    ): self {
        $order = new self($id, $customerId, $limit, $status);
        foreach ($lines as $line) {
            $order->lines[$line->productId] = $line;
        }

        return $order;
    }

    public function addLine(string $productId, Money $unitPrice, int $quantity): void
    {
        $this->assertDraft();

        $existing = $this->lines[$productId] ?? null;
        $line = new OrderLine($productId, $unitPrice, $quantity + ($existing?->quantity ?? 0));

        $lines = $this->lines;
        $lines[$productId] = $line;

        if ($this->sum($lines)->isGreaterThan($this->limit)) {
            throw new DomainException('Order total exceeds the limit');
        }

        $this->lines = $lines;
    }

    public function place(): void
    {
        $this->assertDraft();

        if ($this->lines === []) {
            throw new DomainException('Empty order cannot be placed');
        }

        $this->status = OrderStatus::Placed;
        $this->events[] = new OrderPlaced($this->id, $this->customerId, $this->total());
    }

    public function total(): Money
    {
        return $this->sum($this->lines);
    }

    public function status(): OrderStatus
    {
        return $this->status;
    }

    /** @return list<OrderLine> */
    public function lines(): array
    {
        return array_values($this->lines);
    }

    /** @return list<object> */
    public function releaseEvents(): array
    {
        $events = $this->events;
        $this->events = [];

        return $events;
    }

    private function assertDraft(): void
    {
        if ($this->status !== OrderStatus::Draft) {
            throw new DomainException('Only a draft order can be changed');
        }
    }

    /** @param array<string, OrderLine> $lines */
    private function sum(array $lines): Money
    {
        $total = Money::of(0, $this->limit->currency);
        foreach ($lines as $line) {
            $total = $total->add($line->subtotal());
        }

        return $total;
    }
}

interface OrderRepository
{
    public function get(string $id): Order;

    public function save(Order $order): void;
}
```

Application service:

```php
<?php

declare(strict_types=1);

namespace Shop\Ordering\Application;

use Shop\Ordering\Domain\OrderRepository;

interface Transaction
{
    public function run(callable $work): mixed;
}

interface Outbox
{
    public function add(object ...$events): void;
}

final readonly class PlaceOrder
{
    public function __construct(
        public string $orderId,
    ) {
    }
}

final readonly class PlaceOrderHandler
{
    public function __construct(
        private OrderRepository $orders,
        private Outbox $outbox,
        private Transaction $transaction,
    ) {
    }

    public function handle(PlaceOrder $command): void
    {
        $this->transaction->run(function () use ($command): void {
            $order = $this->orders->get($command->orderId);
            $order->place();

            $this->orders->save($order);
            $this->outbox->add(...$order->releaseEvents());
        });
    }
}
```

На что смотреть:

- Состояние закрыто: `$lines` и `$status` приватные, наружу — `lines()` с копией списка и `status()`.
  Изменить заказ можно только методами `addLine()` и `place()`, и каждый проверяет инварианты до изменения.
- `addLine()` считает сумму на копии строк и присваивает её лишь после проверки лимита: при исключении агрегат
  остаётся в прежнем состоянии.
- `OrderLine` — value object без идентификатора: «изменение количества» создаёт новую строку взамен старой.
- `draft()` — фабрика в форме именованного конструктора, создаёт валидный агрегат; `restore()` нужен только
  репозиторию для восстановления из хранилища и событий не порождает.
- Обработчик не содержит ни одного бизнес-условия. В одной транзакции — один агрегат и запись событий в
  [outbox](../../../../distributed-systems/distributed-transactions/outbox/index.md); резерв остатков и
  уведомление делают подписчики `OrderPlaced` в своих транзакциях
  (см. [Domain Events](../domain-events/index.md)).
- `Transaction` и `Outbox` — порты в терминах [hexagonal](../../hexagonal/index.md); реализации лежат в
  инфраструктуре.

Модель тестируется без БД и фреймворка: создать `Order::draft(...)`, вызвать методы, проверить исключения и
`releaseEvents()`.

## Модули

Модуль у Эванса — часть модели, а не папка: имя берут из языка бизнеса, внутри то, о чём думают вместе.

| По технике | По смыслу |
|---|---|
| `Entities/`, `ValueObjects/`, `Services/` | `Pricing/`, `Checkout/`, `Returns/` |
| изменение правила затрагивает все каталоги | изменение правила лежит в одном |
| имена ничего не говорят о бизнесе | оглавление читает эксперт |

- Внутри контекста модулей столько, сколько тем обсуждают отдельно. Каталог из двух классов заводить рано.
- Агрегат, его value objects, события и интерфейс репозитория лежат рядом.
- Циклическая зависимость двух модулей — признак, что это один модуль или что пропущено понятие.
- Слои `Domain`, `Application`, `Infrastructure` и проверка границ — в [слоях](../../layered-clean-onion/index.md) и
  [модульном монолите](../../modular-monolith/index.md).

## Specification

Правило «подходит ли объект», вынесенное в отдельный объект с именем из домена. Эванс и Фаулер называют три применения:
проверить объект, выбрать подходящие, описать, каким должен быть новый.

Трудность в том, что проверка работает в памяти, а выборка — в SQL. Правило записывают дважды, но в одном классе:

```php
interface OfferSpecification
{
    public function isSatisfiedBy(Offer $offer): bool;

    /** @param Builder<Offer> $query */
    public function apply(Builder $query): void;
}

final readonly class Sellable implements OfferSpecification
{
    public function isSatisfiedBy(Offer $offer): bool
    {
        return ! $offer->is_blocked && $offer->in_stock > 0;
    }

    public function apply(Builder $query): void
    {
        $query->where('is_blocked', false)->where('in_stock', '>', 0);
    }
}
```

Совпадение двух записей держит тест: создать все сочетания полей, отфильтровать обоими способами, сравнить
идентификаторы. Без него они разойдутся, чаще всего на `NULL`.

`apply()` принимает построитель запросов Eloquent, поэтому такой класс годится для варианта 1 из следующего раздела. При
чистой модели в домене остаётся `isSatisfiedBy()`, а условие запроса переезжает в репозиторий.

| Нужна | Не нужна |
|---|---|
| правило проверяют и по нему же выбирают | условие используется в одном месте: хватит метода агрегата |
| правил много, их сочетают | только выборка: хватит scope или query-сервиса |
| эксперт называет правило по имени | `AndSpecification` и `OrSpecification` ради одного `&&` |

## Как уживаться с Active Record ORM

Active Record по Фаулеру — объект, который оборачивает строку таблицы, инкапсулирует доступ к БД и добавляет
доменную логику к этим данным. Eloquent устроен так (см.
[Eloquent](../../../../languages/php/laravel/eloquent/index.md)). Агрегату это мешает в трёх местах: атрибуты
модели публично изменяемы, `save()` доступен откуда угодно, отношения позволяют дойти до чужого агрегата и
изменить его в той же транзакции.

| Вариант | Как выглядит | Цена |
|---------|--------------|------|
| 1. Eloquent-модель и есть агрегат | поведение — методы модели (`$order->place()`), инварианты внутри них; репозиторий — тонкая обёртка над запросами; договорённость «атрибуты и `save()` вне модели и репозитория не трогаем» | инкапсуляция держится на дисциплине и статанализе; дочерние строки — отдельные модели с собственным `save()`; тесты требуют БД |
| 2. Чистая модель + Eloquent как слой хранения | доменные классы как в примере; репозиторий читает Eloquent-записи и собирает агрегат через `restore()`, при сохранении раскладывает обратно | маппинг пишется руками для каждого агрегата; нет identity map и отслеживания изменений — репозиторий сам решает, что обновлять |
| 3. Чистая модель + Data Mapper ORM | ORM (в PHP — Doctrine ORM) сам переносит данные между объектами и БД, домен о нём не знает | второй ORM в Laravel-проекте: отдельные миграции, конфигурация, знания команды |
| 4. Разделить запись и чтение | запись — по варианту 1 или 2 только для core-агрегатов; списки, отчёты, админка — обычный Eloquent и запросы | две манеры работы с данными в одном проекте; нужно правило, где какая |

Набросок репозитория для варианта 2 (`OrderRecord` — Eloquent-модель с отношением `lines`):

```php
<?php

declare(strict_types=1);

namespace Shop\Ordering\Infrastructure;

use Shop\Ordering\Domain\Money;
use Shop\Ordering\Domain\Order;
use Shop\Ordering\Domain\OrderLine;
use Shop\Ordering\Domain\OrderRepository;
use Shop\Ordering\Domain\OrderStatus;

final readonly class EloquentOrderRepository implements OrderRepository
{
    public function get(string $id): Order
    {
        $record = OrderRecord::query()->lockForUpdate()->findOrFail($id);

        $lines = [];
        foreach ($record->lines as $line) {
            $lines[] = new OrderLine(
                $line->product_id,
                Money::of($line->unit_price, $record->currency),
                $line->quantity,
            );
        }

        return Order::restore(
            $record->id,
            $record->customer_id,
            Money::of($record->limit_amount, $record->currency),
            OrderStatus::from($record->status),
            $lines,
        );
    }

    public function save(Order $order): void
    {
        $record = OrderRecord::query()->findOrNew($order->id);
        $record->id = $order->id;
        $record->customer_id = $order->customerId;
        $record->status = $order->status()->value;
        $record->total_amount = $order->total()->amount;
        $record->save();

        $record->lines()->delete();
        foreach ($order->lines() as $line) {
            $record->lines()->create([
                'product_id' => $line->productId,
                'unit_price' => $line->unitPrice->amount,
                'quantity' => $line->quantity,
            ]);
        }
    }
}
```

`lockForUpdate()` блокирует строку корня до конца транзакции и защищает агрегат от конкурентного изменения;
альтернатива — колонка версии и optimistic lock. Сохранение строк через «удалить и вставить»
просто, но для агрегата с сотнями строк дорого — ещё один довод в пользу маленьких агрегатов.
`OrderStatus::from()` бросит `ValueError` на неизвестном значении из БД — для собственных данных это
правильнее, чем молча подставить статус по умолчанию.

Как выбирать. Вариант 1 достаточен, пока инварианты простые и агрегат — одна таблица с парой дочерних.
Вариант 2 оправдан для нескольких core-агрегатов с плотными правилами: цена маппинга платится там, где
ошибка в инварианте дорогая. Перевод всего проекта на вариант 2 или 3 «ради чистоты» обычно означает много
кода без бизнес-логики внутри. Вариант 4 почти всегда сопровождает любой из первых трёх.

### Версия агрегата: optimistic concurrency

`lockForUpdate()` годится, пока команда укладывается в одну короткую транзакцию. Он не помогает, когда между
чтением и записью проходит время вне транзакции: оператор открыл заказ в админке и сохранил через минуту,
обработчик между чтением и записью ходит во внешний сервис. Здесь агрегату дают версию — целочисленную
колонку в строке корня:

- версия читается вместе с агрегатом и хранится в нём (`Order::restore(..., $version)`, геттер `version()`);
- сохранение обновляет корень с условием «версия та же, что была прочитана» и увеличивает её на единицу;
- ноль затронутых строк означает, что агрегат успели изменить, — транзакция откатывается исключением;
- версия принадлежит агрегату, а не таблице: изменение одной только строки заказа тоже обязано поднять
  версию корня, иначе два запроса, меняющие разные строки, вдвоём нарушат инвариант суммы.

Метод `save()` из наброска выше в этом варианте (`get()` — без `lockForUpdate()`):

```php
public function save(Order $order): void
{
    DB::transaction(function () use ($order): void {
        $updated = OrderRecord::query()
            ->whereKey($order->id)
            ->where('version', $order->version())
            ->update([
                'status' => $order->status()->value,
                'total_amount' => $order->total()->amount,
                'version' => $order->version() + 1,
            ]);

        if ($updated === 0) {
            throw new ConcurrentModification($order->id);
        }

        OrderLineRecord::query()->where('order_id', $order->id)->delete();
        foreach ($order->lines() as $line) {
            OrderLineRecord::query()->create([
                'order_id' => $order->id,
                'product_id' => $line->productId,
                'unit_price' => $line->unitPrice->amount,
                'quantity' => $line->quantity,
            ]);
        }
    });
}
```

Набросок не запускался; вставка нового агрегата (версия 1) и импорт фасада `DB` опущены. Проверка версии
стоит первой: пока транзакция не завершилась, обновлённая строка корня заблокирована, и конкурент с той же
версией дождётся коммита, после чего его `UPDATE` не найдёт строку.

Что делать с `ConcurrentModification`, решает application service, а не репозиторий:

| Источник команды | Реакция | Почему |
|------------------|---------|--------|
| Обработчик очереди, идемпотентная команда | перечитать агрегат и выполнить команду заново, 2–3 попытки | решение принимается по свежему состоянию; повтор дёшев |
| HTTP-запрос от человека, правившего форму | 409 Conflict (или 412 при `If-Match` с версией в `ETag`) | человек принимал решение по устаревшим данным; молча перезаписывать или повторять нельзя |
| Команда, после которой уже был вызов внешней системы | компенсация или повтор с ключом идемпотентности | внешний эффект уже случился |

Выбор между блокировкой и версией:

| | `lockForUpdate()` | Версия |
|---|-------------------|--------|
| Конфликты | частые: проигравший ждёт, а не падает | редкие: ожидания нет, цена — повтор |
| Граница | одна транзакция | чтение и запись могут быть в разных запросах |
| Что нужно от кода | один и тот же порядок блокировок, короткие транзакции | условие в каждом `UPDATE` корня и обработка конфликта |
| Риск | deadlock, очередь на горячей строке | starvation: длинная команда раз за разом проигрывает коротким |

Постоянные конфликты версии на одном корне — тот же сигнал, что в правилах выше: агрегат слишком велик.
SQL-механика и сравнение с `FOR UPDATE` — раздел «Оптимистичная блокировка» на странице
[Блокировки PostgreSQL](../../../../databases/relational/postgres/locks/index.md).

## Типичные ошибки

- Anemic model: классы с геттерами и сеттерами, а правила — в сервисах. Симптом — одно и то же условие
  проверяется в нескольких сервисах.
- Репозиторий на каждую таблицу, включая дочерние: внутренние объекты агрегата меняются в обход корня.
- Агрегат ходит в репозиторий, HTTP-клиент или фасад фреймворка — модель перестаёт тестироваться без
  окружения.
- Публичные сеттеры «для ORM» или «для формы» — инвариант обходит любой вызывающий код.
- Событие публикуется в брокер до коммита транзакции или отдельным вызовом после него — dual write; нужен
  outbox.
- Value object с идентификатором и сеттерами — это entity, которой не дали жизненного цикла.

## Проверка примера

Код страницы проверен на PHP 8.5.12: `php -l` для трёх файлов и запуск сценария с in-memory репозиторием
(добавление строк, превышение лимита, оформление, повторное оформление, оформление пустого заказа).
`EloquentOrderRepository` проверен только `php -l` — он требует Laravel и модели `OrderRecord`.
Specification проверена тестом на Laravel 13.49 и PostgreSQL 17: четыре сочетания полей, выборка в памяти и в SQL совпала.

## Источники

- [Eric Evans, Domain-Driven Design Reference (2015)](https://www.domainlanguage.com/wp-content/uploads/2016/05/DDD_Reference_2015-03.pdf)
- [Vaughn Vernon, Effective Aggregate Design, Part I](https://www.dddcommunity.org/wp-content/uploads/files/pdf_articles/Vernon_2011_1.pdf)
- [Vaughn Vernon, Effective Aggregate Design, Part II](https://www.dddcommunity.org/wp-content/uploads/files/pdf_articles/Vernon_2011_2.pdf)
- [Eric Evans, Martin Fowler, Specifications](https://martinfowler.com/apsupp/spec.pdf)
- [Martin Fowler, Active Record](https://martinfowler.com/eaaCatalog/activeRecord.html)
- [Martin Fowler, Data Mapper](https://martinfowler.com/eaaCatalog/dataMapper.html)
- [PHP Manual, Properties (readonly)](https://www.php.net/manual/en/language.oop5.properties.php)
- [PHP Manual, Classes (readonly classes)](https://www.php.net/manual/en/language.oop5.basic.php)
- [PHP Manual, Backed enumerations](https://www.php.net/manual/en/language.enumerations.backed.php)
