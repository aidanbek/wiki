# Eloquent

ORM Laravel по паттерну Active Record: модель — это и строка таблицы, и точка входа для запросов. Страница про
то, где Eloquent создаёт проблемы с производительностью и корректностью и как их закрывать. Сверено с
документацией Laravel 13.x.

## N+1 и eager loading

Отношения по умолчанию загружаются лениво — при первом обращении к свойству. В цикле это даёт один запрос за
списком и по запросу на каждую строку (общее описание — в
[N+1](../../../../databases/performance/n-plus-one/index.md)).

```php
use App\Models\Book;

$books = Book::query()->limit(50)->get();

foreach ($books as $book) {
    echo $book->author->name;
}
```

Здесь 51 запрос. С eager loading — два: `select * from books limit 50` и
`select * from authors where id in (...)`.

```php
use App\Models\Author;
use App\Models\Book;
use Illuminate\Database\Eloquent\Builder;

$books = Book::query()
    ->with(['author:id,name', 'tags', 'publisher.country'])
    ->withCount('reviews')
    ->limit(50)
    ->get();

$authors = Author::query()
    ->with(['books' => fn ($query) => $query->where('published', true)->orderByDesc('published_at')])
    ->get();

$books->loadMissing('translations');

$popular = Book::query()
    ->whereHas('reviews', fn (Builder $query) => $query->where('rating', '>=', 4))
    ->get();
```

- `with('author:id,name')` ограничивает колонки; `id` и внешние ключи в списке обязательны, иначе связь не
  соберётся.
- `withCount('reviews')` добавляет `reviews_count` подзапросом — вместо загрузки коллекции ради `count()`.
- `load()` и `loadMissing()` догружают отношения уже полученной коллекции одним запросом; `loadMissing`
  пропускает уже загруженные.
- `whereHas` фильтрует родителей по наличию связанных строк, но сами отношения не загружает — для этого нужен
  отдельный `with`.

Отношение как метод и как свойство — разные вещи: `$author->books` отдаёт загруженную (или лениво загружаемую)
коллекцию, `$author->books()` строит новый запрос. `$author->books()->count()` в цикле — тот же N+1, только
менее заметный.

### preventLazyLoading

```php
namespace App\Providers;

use Illuminate\Database\Eloquent\Model;
use Illuminate\Support\Facades\Log;
use Illuminate\Support\ServiceProvider;

final class AppServiceProvider extends ServiceProvider
{
    public function boot(): void
    {
        Model::preventLazyLoading();
        Model::preventSilentlyDiscardingAttributes(! $this->app->isProduction());

        if ($this->app->isProduction()) {
            Model::handleLazyLoadingViolationUsing(function (Model $model, string $relation): void {
                Log::warning('Lazy loading', ['model' => $model::class, 'relation' => $relation]);
            });
        }
    }
}
```

С `preventLazyLoading()` ленивое обращение к отношению бросает `LazyLoadingViolationException`. Локально и в
тестах это превращает N+1 в упавший тест; в проде исключение заменяют логированием через
`handleLazyLoadingViolationUsing`, чтобы пропущенный случай не ронял запрос.

Альтернатива — `Model::automaticallyEagerLoadRelationships()`: при первом обращении к отношению у одной модели
коллекции Laravel догружает его сразу для всей коллекции. Это убирает N+1 без правок кода, но скрывает, какие
данные реально нужны обработчику; явный `with` остаётся предпочтительным там, где важен контроль над запросами.

В тестах число запросов фиксируют через `$this->expectsDatabaseQueryCount(3)`.

## Большие выборки: chunk, lazy, cursor

`get()` и `all()` загружают в память всё. Для обхода больших таблиц:

| Метод | Запросы | Память | Eager loading | Особенности |
| --- | --- | --- | --- | --- |
| `chunk(n, fn)` | `LIMIT/OFFSET` на каждую порцию | Одна порция | Да | Нельзя менять колонки из условия выборки — строки «уезжают» между страницами |
| `chunkById(n, fn)` | `WHERE id > last` | Одна порция | Да | Безопасен при изменении строк; свои `orWhere` нужно группировать в замыкание |
| `lazy(n)` / `lazyById(n)` | Те же порции | Одна порция | Да | Возвращает `LazyCollection` — обход одним `foreach` |
| `cursor()` | Один запрос | Одна гидрированная модель | Нет | Драйвер PDO всё равно буферизует сырой результат целиком |

```php
use App\Models\Flight;
use Illuminate\Database\Eloquent\Collection;

Flight::query()
    ->where('departed', true)
    ->chunkById(500, function (Collection $flights): void {
        $flights->each->update(['departed' => false]);
    });

foreach (Flight::query()->with('airline')->lazyById(1000) as $flight) {
    echo $flight->airline->name;
}
```

Выбор: меняем строки, по которым фильтруем, — `chunkById`/`lazyById`; только читаем и нужны отношения —
`lazy`; только читаем, отношений нет и результат умещается в буфер драйвера — `cursor`. `OFFSET`-вариант
(`chunk`) на глубоких страницах ещё и замедляется: БД каждый раз проходит пропускаемые строки.

## Mass assignment

`create()`, `fill()` и `update()` принимают массив — и если в него попадает весь ввод пользователя, запрос с
полем `is_admin=1` меняет колонку, которую никто не собирался открывать. Поэтому модель обязана объявить
разрешённые поля.

```php
namespace App\Models;

use Illuminate\Database\Eloquent\Attributes\Fillable;
use Illuminate\Database\Eloquent\Model;

#[Fillable(['name', 'email'])]
final class Customer extends Model
{
}
```

В Laravel 13 документация описывает атрибуты `#[Fillable]`, `#[Guarded]`, `#[Unguarded]`; в существующем коде
то же задаётся свойствами `$fillable` и `$guarded`.

- Поля вне списка отбрасываются молча. `Model::preventSilentlyDiscardingAttributes()` превращает это в
  исключение — без него опечатка в имени поля выглядит как «сохранение не работает».
- Белый список модели — вторая линия. Первая — передавать в модель только проверенные данные
  (`$request->validated()`), а не `$request->all()`.
- `#[Unguarded]` допустим, когда массив всегда собирается вручную в коде, а не приходит из запроса.

## Транзакции и afterCommit

```php
use App\Jobs\SendOrderConfirmation;
use App\Models\Order;
use Illuminate\Support\Facades\DB;

$order = DB::transaction(function () use ($customer, $items): Order {
    $order = Order::create(['customer_id' => $customer->id]);
    $order->items()->createMany($items);

    SendOrderConfirmation::dispatch($order)->afterCommit();

    return $order;
}, attempts: 3);
```

`DB::transaction()` откатывает транзакцию при исключении и пробрасывает его дальше; `attempts` — число повторов
при deadlock. Замыкание при повторе выполняется заново, поэтому внутри не должно быть необратимых побочных
эффектов: HTTP-вызовов, отправки писем.

Проблема, которую решает `afterCommit`: задача, поставленная в очередь внутри транзакции, может быть взята
воркером раньше коммита. Воркер не найдёт строку (`ModelNotFoundException`) или прочитает старые данные, а при
откате задача выполнится для заказа, которого нет. Варианты:

| Что | Как отложить до коммита |
| --- | --- |
| Одна задача | `->afterCommit()` при dispatch |
| Все задачи соединения | `'after_commit' => true` в `config/queue.php`; распространяется на queued-слушатели, mailables, уведомления и broadcast-события. Точечная отмена — `->beforeCommit()` |
| Событие | Интерфейс `ShouldDispatchAfterCommit` на классе события |
| Observer | Интерфейс `ShouldHandleEventsAfterCommit` |
| Произвольный код | `DB::afterCommit(fn () => ...)` |

Если транзакция откатилась, отложенные задачи отбрасываются; если транзакции нет — выполняются сразу.

`afterCommit` не даёт атомарности «коммит + публикация»: процесс может упасть между коммитом и отправкой в
очередь, и задача потеряется. Там, где потеря недопустима, событие пишут в таблицу в той же транзакции и
публикуют отдельным процессом
([transactional outbox](../../../../distributed-systems/distributed-transactions/outbox/index.md)).

## Касты

```php
namespace App\Models;

use App\Enums\OrderStatus;
use Illuminate\Database\Eloquent\Casts\AsCollection;
use Illuminate\Database\Eloquent\Model;

final class Order extends Model
{
    protected function casts(): array
    {
        return [
            'status' => OrderStatus::class,
            'paid_at' => 'immutable_datetime',
            'total' => 'integer',
            'is_gift' => 'boolean',
            'meta' => 'array',
            'options' => AsCollection::class,
            'card_token' => 'encrypted',
        ];
    }
}
```

- Enum-каст отдаёт экземпляр backed enum; значение, которого нет в enum, даст ошибку при чтении — данные в
  колонке должны быть ограничены на уровне БД или миграцией.
- `immutable_datetime` возвращает `CarbonImmutable`: арифметика с датой не меняет атрибут модели.
- Каст `array` возвращает копию: `$order->meta['k'] = 1` не сохранится, нужно присвоить массив целиком.
  `AsArrayObject` и `AsCollection` отдают объект, изменения которого отслеживаются.
- Деньги не хранят во `float`: целое число минимальных единиц и каст `integer`.

## Когда уходить в query builder

Eloquent платит за удобство гидрацией: на каждую строку создаётся объект с атрибутами, кастами и событиями.
Признаки, что нужен `DB::table()` или сырой SQL:

- Массовые изменения. `Model::where(...)->update([...])` и так выполняется одним запросом и не вызывает события
  `saving`/`updated` — модели не загружаются. То же для `insert()` и `upsert()`: наблюдатели и события модели
  не сработают. Если логика зависит от событий, массовая операция её обойдёт.
- Отчёты и агрегаты с `GROUP BY`, оконными функциями, CTE: результат не является моделью, гидрация бесполезна.
- Выборки на десятки тысяч строк только для чтения (экспорт, индексация): `DB::table()` возвращает `stdClass`
  без накладных расходов модели; `toBase()` превращает Eloquent-запрос в запрос builder-а.
- Запрос, план которого нужно контролировать: проще написать и отлаживать SQL, чем подбирать цепочку методов.

```php
use Illuminate\Support\Facades\DB;

$totals = DB::table('orders')
    ->selectRaw('customer_id, count(*) as orders_count, sum(total) as revenue')
    ->where('created_at', '>=', now()->subDays(30))
    ->groupBy('customer_id')
    ->havingRaw('sum(total) > ?', [100000])
    ->get();

DB::table('products')->upsert(
    [
        ['sku' => 'A-1', 'price' => 1500],
        ['sku' => 'B-2', 'price' => 900],
    ],
    uniqueBy: ['sku'],
    update: ['price'],
);
```

Для `upsert` колонки из `uniqueBy` должны иметь первичный или уникальный индекс (кроме SQL Server); MySQL и
MariaDB этот аргумент игнорируют и используют все уникальные индексы таблицы.

Оставаться в Eloquent стоит для CRUD одной сущности, работы с отношениями и там, где нужны события, касты и
scopes. Смешивать нормально: запись через модели, тяжёлое чтение — через builder.

## Диагностика

- `DB::listen(fn ($query) => logger($query->sql, $query->bindings))` или `->toRawSql()` на запросе — увидеть,
  что реально уходит в БД.
- Много одинаковых `select ... where id = ?` подряд в логе — N+1; `preventLazyLoading` покажет место.
- Память растёт линейно от размера выборки — `get()` вместо `lazy()`/`chunkById()`.
- Задача падает с `ModelNotFoundException` сразу после создания записи — dispatch внутри транзакции без
  `afterCommit`.

## См. также

- [N+1](../../../../databases/performance/n-plus-one/index.md) — проблема вне привязки к ORM.
- [Queues](../queues/index.md) — задачи и транзакции, идемпотентность.
- [PHP Testing](../../../../testing/php-testing/index.md) — фабрики и тесты с БД.

## Источники

- [Laravel 13.x: Eloquent — Getting Started](https://laravel.com/docs/13.x/eloquent)
- [Laravel 13.x: Eloquent — Relationships](https://laravel.com/docs/13.x/eloquent-relationships)
- [Laravel 13.x: Eloquent — Mutators & Casting](https://laravel.com/docs/13.x/eloquent-mutators)
- [Laravel 13.x: Database — Transactions](https://laravel.com/docs/13.x/database)
- [Laravel 13.x: Queues — Jobs & Database Transactions](https://laravel.com/docs/13.x/queues)
- [Laravel 13.x: Events](https://laravel.com/docs/13.x/events)
