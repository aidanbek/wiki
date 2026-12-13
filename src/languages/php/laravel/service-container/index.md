# Laravel Service Container

Контейнер Laravel создаёт объекты и внедряет их зависимости. Понимать его нужно по двум причинам: время жизни
объектов определяет, где появится разделяемое состояние, а способ получения зависимости (конструктор, фасад,
`app()`) — насколько код тестируем и читаем. Сверено с документацией Laravel 13.x.

## Автосвязывание

Класс без интерфейсов в зависимостях регистрировать не нужно: контейнер читает типы параметров конструктора
через Reflection и рекурсивно создаёт всё дерево.

```php
namespace App\Services;

use App\Repositories\OrderRepository;
use Psr\Log\LoggerInterface;

final class OrderService
{
    public function __construct(
        private readonly OrderRepository $orders,
        private readonly LoggerInterface $logger,
    ) {}
}
```

Автосвязывание работает в конструкторах контроллеров, задач, слушателей, middleware, в методах контроллеров и
в `handle()` задач. Регистрация нужна в трёх случаях: зависимость объявлена интерфейсом, объекту нужен
скаляр (ключ, URL, таймаут) или важно время жизни.

Цена: граф разрешается рефлексией во время выполнения, а не компилируется заранее. Ошибка конфигурации
(незарегистрированный интерфейс, циклическая зависимость) проявится не при сборке, а при первом разрешении —
`BindingResolutionException: Target [X] is not instantiable`. Ловится это тестом, который разрешает из
контейнера ключевые сервисы.

## Binding и время жизни

```php
namespace App\Providers;

use App\Contracts\PaymentGateway;
use App\Services\CartContext;
use App\Services\ExchangeRates;
use App\Services\StripeGateway;
use Illuminate\Contracts\Foundation\Application;
use Illuminate\Support\ServiceProvider;

final class AppServiceProvider extends ServiceProvider
{
    public function register(): void
    {
        $this->app->bind(PaymentGateway::class, StripeGateway::class);

        $this->app->singleton(ExchangeRates::class, function (Application $app) {
            return new ExchangeRates($app->make('cache.store'), ttl: 600);
        });

        $this->app->scoped(CartContext::class);
    }
}
```

| Метод | Сколько экземпляров | Когда брать |
| --- | --- | --- |
| `bind` | Новый на каждое разрешение | Объекты без дорогой инициализации; значение по умолчанию |
| `singleton` | Один на всё время жизни приложения | Клиенты, пулы, кэши без данных запроса |
| `scoped` | Один на запрос или задачу; сбрасывается, когда воркер Octane берёт новый запрос или воркер очереди — новую задачу | Всё, что хранит состояние текущего запроса: пользователь, tenant, корзина |
| `instance` | Уже созданный объект | Подмена в тестах, объекты из bootstrap |

Под FPM `singleton` и `scoped` неразличимы — процесс живёт один запрос. Разница появляется в Octane и в
воркерах очередей: `singleton` с данными запроса там превращается в утечку между пользователями
(см. [Octane](../octane/index.md)). Поэтому состояние запроса сразу регистрируют как `scoped`.

Есть варианты `bindIf`, `singletonIf`, `scopedIf` — регистрируют, только если привязки ещё нет (полезно в
пакетах). То же самое можно объявить атрибутами на самом классе или интерфейсе:

```php
namespace App\Contracts;

use App\Services\FakeEventPusher;
use App\Services\RedisEventPusher;
use Illuminate\Container\Attributes\Bind;
use Illuminate\Container\Attributes\Singleton;

#[Bind(RedisEventPusher::class)]
#[Bind(FakeEventPusher::class, environments: ['local', 'testing'])]
#[Singleton]
interface EventPusher
{
    public function push(string $event, array $payload): void;
}
```

Атрибуты (`Bind`, `Singleton`, `Scoped` из `Illuminate\Container\Attributes`) убирают регистрацию из
провайдера, но разворачивают зависимость: интерфейс начинает знать о своей реализации. В доменном слое, который
не должен зависеть от инфраструктуры, привязку оставляют в провайдере.

## Contextual binding

Один интерфейс — разные реализации для разных потребителей:

```php
use App\Http\Controllers\PhotoController;
use App\Http\Controllers\VideoController;
use App\Services\ReportAggregator;
use Illuminate\Contracts\Filesystem\Filesystem;
use Illuminate\Support\Facades\Storage;

$this->app->when(PhotoController::class)
    ->needs(Filesystem::class)
    ->give(fn () => Storage::disk('local'));

$this->app->when(VideoController::class)
    ->needs(Filesystem::class)
    ->give(fn () => Storage::disk('s3'));

$this->app->when(ReportAggregator::class)
    ->needs('$timezone')
    ->giveConfig('app.timezone');

$this->app->when(ReportAggregator::class)
    ->needs('$reports')
    ->giveTagged('reports');
```

`needs('$name')` внедряет скаляр по имени параметра, `giveConfig` берёт значение из конфигурации, `giveTagged` —
все привязки с тегом. Для частых случаев есть контекстные атрибуты прямо в сигнатуре: `Config`, `Storage`,
`Cache`, `DB`, `Log`, `Auth`, `RouteParameter`, `Tag` и другие.

```php
namespace App\Services;

use Illuminate\Container\Attributes\Config;
use Illuminate\Container\Attributes\Storage;
use Illuminate\Contracts\Filesystem\Filesystem;

final class InvoiceExporter
{
    public function __construct(
        #[Storage('s3')] private readonly Filesystem $disk,
        #[Config('app.timezone')] private readonly string $timezone,
    ) {}
}
```

`extend()` декорирует уже зарегистрированный сервис — так добавляют кэширующую или логирующую обёртку, не трогая
исходную привязку:

```php
use App\Services\CachedExchangeRates;
use App\Services\ExchangeRates;
use Illuminate\Contracts\Foundation\Application;

$this->app->extend(ExchangeRates::class, function (ExchangeRates $rates, Application $app) {
    return new CachedExchangeRates($rates, $app->make('cache.store'));
});
```

## Service providers

Провайдер — место, где приложение и пакеты регистрируют привязки и выполняют начальную настройку. Провайдеры
приложения перечислены в `bootstrap/providers.php`.

| Метод | Когда вызывается | Что можно |
| --- | --- | --- |
| `register()` | У всех провайдеров по очереди, до любого `boot()` | Только привязки в контейнер |
| `boot()` | После того как зарегистрированы все провайдеры | Слушатели событий, маршруты, макросы, view composers; зависимости внедряются в параметры метода |

Обращение к другому сервису в `register()` — классическая ошибка: провайдер этого сервиса мог ещё не
отработать, и поведение зависит от порядка в списке.

Простые привязки объявляют свойствами `$bindings` и `$singletons` (массив «интерфейс → реализация»). Провайдер,
который только регистрирует привязки, можно сделать отложенным: реализовать
`Illuminate\Contracts\Support\DeferrableProvider` и вернуть список сервисов из `provides()`. Такой провайдер
не загружается, пока один из его сервисов не запросят — это экономит время загрузки под FPM.

## Facades: как устроены и чем платим

Фасад — класс со статическим интерфейсом, за которым стоит объект из контейнера. `Cache::get('key')` работает
так: у класса `Cache` нет статического метода `get`; базовый `Facade` перехватывает вызов в `__callStatic()`,
берёт из контейнера сервис по ключу из `getFacadeAccessor()` (для `Cache` это `'cache'`) и вызывает метод на
нём.

```php
namespace App\Support\Facades;

use Illuminate\Support\Facades\Facade;

final class Rates extends Facade
{
    protected static function getFacadeAccessor(): string
    {
        return \App\Services\ExchangeRates::class;
    }
}
```

Из этого следует, что фасад — не «статика» в плохом смысле: объект можно подменить в тесте
(`Cache::shouldReceive('get')->with('key')->andReturn('value')`, `Queue::fake()`). Хелперы (`cache()`,
`config()`, `view()`) — то же самое в виде функций: по документации, практической разницы с фасадом нет.

Чем платим:

- Скрытые зависимости. Конструктор не показывает, что нужно классу; документация называет главным риском
  «scope creep» — класс тихо обрастает обязанностями, потому что новый фасад не удлиняет конструктор.
- Привязка к фреймворку и контейнеру: класс с фасадом нельзя создать через `new` в unit-тесте без загруженного
  приложения.
- Статический анализ видит `__callStatic`, а не реальный метод: нужны Larastan или `@method`-аннотации.
- По сути это [Service Locator](../../../../fundamentals/design-patterns/dependency-management/service-locator/index.md)
  с удобным синтаксисом — со всеми его свойствами.

Рабочее правило: в доменных и прикладных сервисах — внедрение через конструктор; фасады и хелперы — на краях
(маршруты, контроллеры, провайдеры, консольные команды, тесты), где зависимость от фреймворка и так
неизбежна. То же относится к `app(Foo::class)` и `resolve()` внутри бизнес-кода.

Real-time facades (`use Facades\App\Contracts\Publisher;`) превращают в фасад любой класс без объявления.
Скрытая зависимость при этом ещё менее заметна; в коде, который проверяется статическим анализом, их избегают.

## PSR-11

PSR-11 — стандарт PHP-FIG на минимальный интерфейс контейнера для чтения (пакет `psr/container`). Как сервисы
регистрируются, стандарт не описывает — только как их достать:

```php
namespace Psr\Container;

interface ContainerInterface
{
    public function get(string $id);

    public function has(string $id): bool;
}
```

- `get()` возвращает запись по строковому идентификатору; для неизвестного идентификатора бросает
  `NotFoundExceptionInterface`, при любой другой ошибке сборки — `ContainerExceptionInterface` (первый интерфейс
  наследует второй).
- `has()` отвечает, известен ли идентификатор. `true` не гарантирует, что `get()` отработает, — только что он не
  бросит «не найдено».
- Типы аргументов появились в `psr/container` 1.1, возвращаемый тип `has()` — в 2.0.

Контейнер Laravel реализует этот интерфейс: `Illuminate\Contracts\Container\Container` наследует
`Psr\Container\ContainerInterface`, а `Psr\Container\ContainerInterface` в подсказке типа разрешается в сам
контейнер приложения.

```php
use Psr\Container\ContainerInterface;

final class HandlerLocator
{
    /**
     * @param array<class-string, class-string> $handlers
     */
    public function __construct(
        private readonly ContainerInterface $container,
        private readonly array $handlers,
    ) {
    }

    public function handlerFor(object $command): object
    {
        return $this->container->get($this->handlers[$command::class]);
    }
}
```

Особенности реализации Laravel, о которые спотыкаются:

- `has($id)` — это `bound($id)`: для класса без явной привязки он вернёт `false`, хотя `get()` и `make()` соберут
  такой класс автосвязыванием. Библиотека, которая перед `get()` проверяет `has()`, с Laravel не увидит
  автосвязываемые классы — их приходится привязывать явно.
- `get()` не принимает параметры: аналог `makeWith()` в стандарте отсутствует.
- Исключения: если идентификатор не привязан и собрать его не удалось, `get()` заворачивает любую ошибку сборки в
  `Illuminate\Container\EntryNotFoundException` (реализует `NotFoundExceptionInterface`); если привязан —
  пробрасывает исходное исключение, обычно `BindingResolutionException` (реализует
  `ContainerExceptionInterface`). «Не найдено» от Laravel поэтому может означать «найдено, но не собралось».

Зачем это нужно прикладному разработчику. Стандарт сам предупреждает: объект не должен получать контейнер, чтобы
доставать из него свои зависимости, — это Service Locator, и зависимости перестают быть видны в конструкторе
(см. раздел про фасады выше). `ContainerInterface` в конструкторе оправдан в инфраструктурном коде, который по
своей сути выбирает сервис во время выполнения: шина команд, реестр обработчиков, фабрика стратегий, как в
примере. Его выгода перед `Illuminate\Contracts\Container\Container` — такой класс не зависит от Laravel и
переносится в пакет, работающий с Symfony DI или PHP-DI. Узкая альтернатива для одного отложенного сервиса —
замыкание-фабрика или контекстная привязка, а не весь контейнер.

## Диагностика

| Симптом | Причина |
| --- | --- |
| `Target [Interface] is not instantiable` | Нет привязки интерфейса или провайдер не добавлен в `bootstrap/providers.php` |
| `Unresolvable dependency resolving [Parameter #0 [ <required> string $apiKey ]]` | Скаляр в конструкторе без `needs('$apiKey')->give(...)` или контекстного атрибута |
| В тесте подмена через `instance()` не действует | Сервис уже разрешён и сохранён в другом синглтоне до подмены |
| Данные одного запроса видны в другом (Octane, очереди) | `singleton` вместо `scoped` либо объект запроса, захваченный в конструкторе синглтона |
| Привязка из пакета перекрывает свою | Порядок провайдеров; пакет должен использовать `bindIf`/`singletonIf` |

## См. также

- [Service Container (паттерн)](../../../../fundamentals/design-patterns/dependency-management/service-container/index.md)
  и [Dependency Injection](../../../../fundamentals/design-patterns/dependency-management/dependency-injection/index.md).
- [Octane](../octane/index.md) — время жизни объектов в долгоживущем процессе.
- [PHP Testing](../../../../testing/php-testing/index.md) — подмена сервисов и фейки фасадов.

## Источники

- [Laravel 13.x: Service Container](https://laravel.com/docs/13.x/container)
- [Laravel 13.x: Service Providers](https://laravel.com/docs/13.x/providers)
- [Laravel 13.x: Facades](https://laravel.com/docs/13.x/facades)
- [Laravel 13.x: Octane](https://laravel.com/docs/13.x/octane) — раздел Dependency Injection and Octane.
- [PSR-11: Container interface](https://www.php-fig.org/psr/psr-11/)
