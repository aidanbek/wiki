# Integration Testing

Интеграционный тест проверяет код вместе с тем, что лежит за границей процесса: базой данных, Redis, брокером,
поисковым индексом, чужим HTTP API. Unit-тест отвечает на вопрос «верна ли логика», интеграционный — «верно ли мы
разговариваем с инфраструктурой»: SQL выполняется, блокировка берётся, сообщение уходит в нужный exchange, маппинг
индекса принимает документ. В Laravel это большая часть каталога `tests/Feature`; синтаксис, HTTP-ассерты и фейки
описаны в [PHP Testing](../php-testing/index.md), здесь — устройство окружения и изоляции.

Сверено с документацией Laravel 13, PostgreSQL 18, Testcontainers (декабрь 2026). Код на странице не запускался.

## Что проверять интеграционно

| Что | Почему не unit-тестом |
| --- | --- |
| Репозитории и запросы с содержательным SQL | Ошибка живёт в SQL, индексе, типе колонки, а не в PHP |
| Эндпоинт целиком: маршрут, middleware, валидация, БД, ответ | Ломается на стыках, каждый слой по отдельности верен |
| Транзакции, блокировки, уникальные ограничения | Поведение задаёт СУБД |
| Публикация и разбор сообщений шины | Сериализация, routing key, заголовки |
| Запросы и маппинг Elasticsearch | Анализаторы и релевантность считает движок |
| Lua-скрипты, блокировки и TTL в Redis | Драйвер `array` их не исполняет |

Чистую логику (расчёт цены, переходы статусов заказа, разбор строки прайса) интеграционно не дублируют: она
проверяется быстрее и полнее в [unit-тестах](../unit-testing/index.md).

## Изоляция данных в БД

Каждый тест должен стартовать с известного состояния. Способов четыре, отличаются ценой и тем, что они скрывают.

| Способ | Как работает | Цена на тест | Что нельзя проверить |
| --- | --- | --- | --- |
| Откат транзакцией | Тест идёт внутри транзакции, в конце `ROLLBACK` | Минимальная | Всё, что требует настоящего `COMMIT` или второго соединения |
| Truncate | После теста таблицы очищаются | Растёт с числом таблиц | Ничего, но медленно |
| Пересоздание схемы | `migrate:fresh` на каждый тест | Секунды | Ничего, но неприемлемо медленно |
| Шаблонная база | Чистая база копируется из шаблона средствами СУБД | Доли секунды на копию | Ничего; нужна своя обвязка |

### Откат транзакцией

`RefreshDatabase` — вариант по умолчанию. По исходникам Laravel 13: при первом тесте процесса трейт выполняет
`migrate:fresh` (флаг `RefreshDatabaseState::$migrated` статический, то есть один раз на процесс), затем каждый тест
открывает транзакцию на соединениях из свойства `$connectionsToTransact` (по умолчанию — только соединение по
умолчанию) и в конце делает `rollBack`. `LazilyRefreshDatabase` делает то же, но откладывает миграцию и транзакцию до
первого обращения теста к БД: полезно, когда трейт подключён в базовом `TestCase`, а половина тестов в БД не ходит.
`DatabaseTransactions` только оборачивает тест в транзакцию и схему не пересоздаёт.

Чего транзакция теста не покажет:

- Второе соединение не видит данных теста: воркер очереди в отдельном процессе, браузер в Dusk, параллельная
  транзакция в тесте на гонку. Документация Dusk прямо запрещает `RefreshDatabase` по этой причине.
- Ошибки, возникающие на `COMMIT`: отложенные ограничения (`DEFERRABLE INITIALLY DEFERRED`), ошибки сериализации
  на уровнях `REPEATABLE READ` и `SERIALIZABLE`.
- Блокировки между транзакциями, `SELECT ... FOR UPDATE SKIP LOCKED`, взаимные блокировки.
- `now()` в PostgreSQL возвращает время начала транзакции, поэтому внутри теста оно не движется; последовательности
  (`nextval`) при откате не возвращаются — тест, ожидающий `id = 1`, упадёт на втором запуске.
- Вложенные транзакции приложения превращаются в savepoint'ы. Колбэки `DB::afterCommit()` и задачи с `afterCommit`
  Laravel в тестах выполняет за счёт собственного менеджера транзакций, но код, который полагается на
  «данные уже видны другим», проверен не будет.

### Truncate

`DatabaseTruncation` мигрирует базу на первом тесте, а между тестами очищает таблицы (все, кроме `migrations`).
Набор сужают свойствами `$tablesToTruncate`, `$exceptTables`, `$connectionsToTruncate`; справочники, которые не
хочется заливать заново, выносят в `$exceptTables`. Данные в таком тесте закоммичены, поэтому это режим для тестов
на конкуренцию и для всего, что читает базу из другого процесса.

Тест на то, что резерв остатка действительно берёт блокировку строки:

```php
<?php

declare(strict_types=1);

use App\Catalog\Offer;
use App\Stock\ReserveStock;
use Illuminate\Database\QueryException;
use Illuminate\Foundation\Testing\DatabaseTruncation;
use Illuminate\Support\Facades\DB;

pest()->use(DatabaseTruncation::class);

it('waits for the row lock while another checkout holds the offer', function () {
    $offer = Offer::factory()->create(['stock' => 1]);

    $first = DB::connection('pgsql');
    $first->beginTransaction();
    $first->table('offers')->where('id', $offer->id)->lockForUpdate()->first();

    $second = DB::connection('pgsql_second');
    $second->statement("SET lock_timeout = '200ms'");

    expect(fn () => (new ReserveStock($second))->handle($offer->id, quantity: 1))
        ->toThrow(QueryException::class);

    $first->rollBack();

    expect($offer->fresh()->stock)->toBe(1);
});
```

Такие тесты держат в отдельной группе: их мало, они медленнее, и транзакционный трейт им противопоказан.

### Шаблонная база

PostgreSQL умеет создавать базу копированием другой: `CREATE DATABASE ... TEMPLATE ...`. Шаблон мигрируют и
наполняют справочниками один раз, дальше каждая копия — файловая операция без выполнения миграций.

```shell
createdb -h postgres -U app shop_template
DB_DATABASE=shop_template php artisan migrate --force --seed
for i in 1 2 3 4; do
  createdb -h postgres -U app --template=shop_template "shop_test_$i"
done
```

- К шаблону в момент копирования не должно быть подключений, иначе `CREATE DATABASE` завершится ошибкой.
- С `RefreshDatabase` выигрыша не будет: трейт всё равно выполнит `migrate:fresh` в начале каждого процесса. Шаблон
  сочетают с `DatabaseTransactions` либо с собственным трейтом, который пересоздаёт базу из шаблона для группы тестов.
- Более дешёвый первый шаг — `php artisan schema:dump --prune`: сотни миграций сворачиваются в один SQL-файл, и
  `migrate:fresh` перестаёт быть заметным. Для PostgreSQL в образе с тестами нужен `psql`.

### Что выбрать

- По умолчанию — `RefreshDatabase` (или `LazilyRefreshDatabase` в базовом классе).
- Тесты на блокировки, гонки, отложенные ограничения, код с несколькими соединениями — `DatabaseTruncation` в
  отдельной группе.
- Миграции идут дольше десятка секунд на процесс — `schema:dump`; если и этого мало — шаблонная база.

## Параллельный запуск: база на процесс

`php artisan test --parallel` (пакет `brianium/paratest`) запускает по процессу на ядро. Для каждого процесса Laravel
создаёт и мигрирует отдельную базу, добавляя к имени суффикс `_test_{токен}`: при `DB_DATABASE=shop` это `shop_test_1`,
`shop_test_2`, при `DB_DATABASE=shop_test` — `shop_test_test_1`. Базы переживают запуск;
`--recreate-databases` пересоздаёт их. База на процесс снимает конфликты в SQL, но всё остальное общее состояние
остаётся общим: ключи Redis, индексы Elasticsearch, очереди брокера, файлы в `storage`.

```php
<?php

declare(strict_types=1);

namespace App\Providers;

use Illuminate\Support\Facades\ParallelTesting;
use Illuminate\Support\ServiceProvider;

final class AppServiceProvider extends ServiceProvider
{
    public function boot(): void
    {
        ParallelTesting::setUpTestCase(function (int $token): void {
            config([
                'database.redis.options.prefix' => "shop_test_{$token}:",
                'search.index_prefix' => "test_{$token}_",
                'filesystems.disks.local.root' => storage_path("framework/testing/{$token}"),
            ]);
        });
    }
}
```

`ParallelTesting::setUpTestDatabase()` вызывается при создании базы процесса — в нём заливают справочники.
Вне хуков токен доступен как `ParallelTesting::token()`. Тест, который падает только в параллельном режиме, почти
всегда делит с соседом ресурс вне БД или зависит от порядка выполнения (см.
[flaky-тесты](../flaky-tests/index.md)).

## Почему SQLite in-memory вместо PostgreSQL даёт ложную уверенность

Шаблон приложения Laravel запускает тесты на SQLite `:memory:`. Это быстро и не требует сервисов, но тесты проверяют
другую СУБД. Зелёный набор на SQLite говорит о PostgreSQL меньше, чем кажется:

| Область | SQLite | PostgreSQL |
| --- | --- | --- |
| Типы | Тип колонки — рекомендация: строка ляжет в `INTEGER` | Строгая типизация, ошибка при несовпадении |
| Деньги | Точного `numeric` нет | `numeric(12,2)` хранится точно |
| Блокировки | Один писатель на файл, блокировок строк нет | Блокировки строк, `SKIP LOCKED`, взаимные блокировки |
| Изоляция | Запись последовательна | `READ COMMITTED` по умолчанию, ошибки сериализации на строгих уровнях |
| JSON | Функции `json_*` (с 3.45 — `jsonb_*`), без операторов `@>`, `?` и GIN | `jsonb`, операторы `@>`, `?`, индексы GIN |
| Поиск по строкам | `LIKE` регистронезависим для ASCII, `ILIKE` нет | `LIKE` регистрозависим, есть `ILIKE`, `pg_trgm`, полнотекст |
| Миграции | Ограниченный `ALTER TABLE`, пересоздание таблиц | Транзакционный DDL, `CREATE INDEX CONCURRENTLY` |
| Диалект | Нет `DISTINCT ON`, массивов, `tsvector` | Есть |

Следствия на практике:

- Запрос с операторами `jsonb` или `DISTINCT ON` в тесте не выполнится, и его либо не покрывают, либо переписывают хуже ради
  тестов.
- Вставка строки в числовую колонку, нарушение точности суммы, чувствительность `LIKE` к регистру проходят на SQLite
  и падают в проде.
- Конкурентность резерва остатка на SQLite проверить нельзя вообще.

Правило: тестовая СУБД — та же, того же мажора, что и в проде. Цена — контейнер в `services` и несколько секунд на
старт; PostgreSQL для тестов ускоряют отключением надёжности записи (`fsync=off`, `full_page_writes=off`), как в
[пайплайне Laravel-сервиса](../../tools-and-setup/ci-cd/gitlab-ci/laravel-pipeline/index.md).

## Тесты миграций

`RefreshDatabase` проверяет только то, что миграции накатываются на пустую базу. Этого мало:

- **С нуля и по шагам.** Отдельный джоб выполняет `migrate:fresh`, затем откат и повторный накат последних миграций —
  ловит несимметричный `down()` и миграции, зависящие от данных.
- **На копии продовой схемы.** Миграцию из MR накатывают на базу, восстановленную из обезличенного дампа: видно время
  выполнения и то, что `NOT NULL` или уникальный индекс не ломаются на реальных данных.
- **Блокировки.** Для миграций на больших таблицах выставляют `lock_timeout` и проверяют, что миграция его
  переживает; приёмы — в [zero-downtime миграциях](../../databases/migrations/zero-downtime/index.md).
- **Перенос данных.** Логику backfill выносят из файла миграции в класс или команду и тестируют как обычный код:
  фабрики создают «старое» состояние, тест вызывает перенос и проверяет результат, включая повторный запуск.

```yaml
migrations:
  stage: test
  extends: .php
  services:
    - name: postgres:18-alpine
      alias: postgres
  variables:
    POSTGRES_DB: shop_test
    POSTGRES_USER: app
    POSTGRES_PASSWORD: secret
    DB_CONNECTION: pgsql
    DB_HOST: postgres
    DB_DATABASE: shop_test
    DB_USERNAME: app
    DB_PASSWORD: secret
  script:
    - until pg_isready -h postgres -U app; do sleep 1; done
    - php artisan migrate:fresh --force
    - php artisan migrate:rollback --step=5 --force
    - php artisan migrate --force
  rules:
    - changes:
        - database/migrations/**/*
```

```php
<?php

declare(strict_types=1);

use App\Orders\Backfill\FillOrderTotals;
use App\Orders\Order;

it('fills totals for legacy orders and is safe to rerun', function () {
    $legacy = Order::factory()->hasItems(2, ['price' => 1500, 'quantity' => 2])->create(['total' => null]);
    $filled = Order::factory()->create(['total' => 9900]);

    app(FillOrderTotals::class)->run(chunk: 100);
    app(FillOrderTotals::class)->run(chunk: 100);

    expect($legacy->fresh()->total)->toBe(6000)
        ->and($filled->fresh()->total)->toBe(9900);
});
```

## Очереди и шина сообщений

Три уровня, каждый отвечает на свой вопрос:

| Уровень | Средство | Что доказывает |
| --- | --- | --- |
| Постановка | `Queue::fake()`, `Bus::fake()` | Задача поставлена с нужными данными и в нужную очередь |
| Логика задачи | Вызов `handle()` или `dispatchSync()` | Задача делает то, что должна, включая повтор и идемпотентность |
| Транспорт | Настоящий брокер в `services` | Сообщение сериализуется, маршрутизируется и читается |

- `QUEUE_CONNECTION=sync` выполняет задачу внутри запроса: порядок относительно коммита транзакции и сериализация
  моделей отличаются от прода. Это удобный режим для сквозного сценария, но не доказательство работы очереди.
- Обработчик сообщения шины тестируют напрямую: на вход — тело сообщения из фикстуры, совпадающей с
  [контрактом](../contract-testing/index.md), дважды подряд, чтобы проверить
  [идемпотентность](../../distributed-systems/distributed-transactions/idempotent-consumer/index.md).
- Один-два теста на сервис идут через настоящий RabbitMQ: проверяют топологию и формат на проводе.

```php
<?php

declare(strict_types=1);

use App\Bus\OrderEventPublisher;
use App\Orders\Order;
use PhpAmqpLib\Connection\AMQPStreamConnection;

it('routes OrderPaid to subscribers of order.paid', function () {
    $connection = new AMQPStreamConnection(config('bus.host'), 5672, config('bus.user'), config('bus.password'));
    $channel = $connection->channel();
    [$queue] = $channel->queue_declare('', false, false, true, true);
    $channel->queue_bind($queue, 'orders', 'order.paid');

    $order = Order::factory()->paid()->create();
    app(OrderEventPublisher::class)->orderPaid($order);

    $message = null;
    $deadline = microtime(true) + 2.0;
    while ($message === null && microtime(true) < $deadline) {
        $message = $channel->basic_get($queue, true);
        usleep(20_000);
    }

    expect($message)->not->toBeNull()
        ->and(json_decode($message->getBody(), true, flags: JSON_THROW_ON_ERROR))
        ->toMatchArray(['order_id' => $order->id, 'status' => 'paid']);

    $connection->close();
});
```

Эксклюзивная очередь с именем от брокера изолирует тест от соседей и удаляется вместе с соединением. Ожидание —
опрос с дедлайном, а не `sleep()` фиксированной длины. Гарантии доставки на стороне брокера — в
[надёжной доставке RabbitMQ](../../infrastructure/message-queues/rabbitmq/reliability/index.md).

## Redis

В тестовом окружении Laravel переключает кэш и сессии на драйвер `array`. Для кода, который использует кэш как кэш,
этого достаточно. Для кода, который опирается на свойства Redis, нужен настоящий сервер:

- Lua-скрипты и транзакции `MULTI` (атомарный резерв, счётчики лимитов);
- блокировки между процессами (`Cache::lock()` на `array` живёт в памяти одного процесса);
- TTL и вытеснение, структуры (sorted set, stream), pub/sub;
- сериализация: в `array` объект хранится как есть, в Redis — проходит через сериализатор.

Изоляция: префикс ключей или номер базы по токену процесса и `flushdb` в `setUp` для тестов этой группы. Время жизни
ключа проверяют чтением `TTL`, а не ожиданием: `travelTo()` двигает часы PHP, но не часы Redis.

## Elasticsearch

Мок клиента проверяет, что приложение собрало JSON, но не то, что запрос находит нужное. Релевантность, анализаторы
и маппинг проверяются только на настоящем узле.

```php
<?php

declare(strict_types=1);

use App\Search\ProductIndex;
use App\Search\ProductSearch;

beforeEach(function () {
    $this->index = config('search.index_prefix') . 'products_' . bin2hex(random_bytes(4));
    app(ProductIndex::class)->create($this->index);
});

afterEach(function () {
    app(ProductIndex::class)->drop($this->index);
});

it('ranks exact article match above partial name match', function () {
    $index = app(ProductIndex::class);
    $index->put($this->index, ['id' => 1, 'article' => 'GDB1550', 'name' => 'Колодки тормозные передние']);
    $index->put($this->index, ['id' => 2, 'article' => 'XX-77', 'name' => 'Датчик износа колодок GDB1550']);
    $index->refresh($this->index);

    $ids = app(ProductSearch::class)->in($this->index)->query('gdb1550')->ids();

    expect($ids)->toBe([1, 2]);
});
```

- Индекс создаётся из того же описания маппинга и анализаторов, что и в проде, — иначе тест проверяет другой индекс.
- Поиск near real-time: документ виден после refresh. В тесте вызывают `_refresh` явно или индексируют с
  `refresh=true`; `sleep(1)` — источник нестабильности.
- Имя индекса уникально для теста или процесса, после теста индекс удаляется.
- В CI узел поднимают в режиме `discovery.type=single-node` с `xpack.security.enabled=false` и ограниченной кучей
  (`ES_JAVA_OPTS=-Xms512m -Xmx512m`); готовность ждут запросом `_cluster/health`.
- Набор «запрос — ожидаемые первые позиции» на эталонном каталоге ловит регрессии релевантности при смене
  анализатора; подробнее — [запросы и релевантность](../../databases/nosql/search/elasticsearch/queries-and-relevance/index.md).

## Внешние HTTP API

- Базовый слой — `Http::fake()` с `Http::preventStrayRequests()` в базовом `TestCase` (примеры — в
  [PHP Testing](../php-testing/index.md)): ни один тест не ходит во внешнюю сеть.
- Ответы фейка берут из реальных ответов провайдера и хранят как фикстуры; выдуманный JSON проверяет представление
  автора о чужом API. За тем, чтобы фикстуры не разошлись с реальностью, следят
  [контрактные тесты](../contract-testing/index.md).
- Обязательные сценарии для каждой интеграции: успех, 4xx с телом ошибки, 5xx, таймаут, обрыв соединения, повтор с тем
  же ключом идемпотентности. `Http::sequence()` задаёт серию ответов для проверки повторов.
- Тесты против песочницы провайдера не блокируют MR: они зависят от чужой доступности. Их запускают по расписанию и
  разбирают падения как сигнал об изменении API.

## Testcontainers против `services` в CI

| | `services` в GitLab CI | Testcontainers |
| --- | --- | --- |
| Кто поднимает зависимость | Раннер до старта джоба | Код теста через Docker API |
| Жизненный цикл | Один контейнер на джоб | На тест, на набор, на процесс — как напишешь |
| Адрес | Фиксированный alias и порт | Случайный порт на хосте, адрес выдаёт библиотека |
| Ожидание готовности | Своим циклом (`pg_isready`) | Стратегии ожидания: порт, лог, HTTP, healthcheck |
| Локальный запуск | Отдельно: docker compose | Тот же код, что и в CI |
| Требования к раннеру | Никаких особых | Доступ к Docker: DinD или сокет хоста |

`services` проще и не требует привилегий: для Laravel-сервиса с PostgreSQL и Redis это вариант по умолчанию, а
локально то же окружение даёт docker compose. Testcontainers оправдан, когда тестам нужны контейнеры с разной
конфигурацией, чистый экземпляр на группу тестов или управление зависимостью из теста (остановить брокер, проверить
переподключение). В Go это стандартный путь; для PHP есть пакет `testcontainers/testcontainers` (`PostgresContainer`,
`GenericContainer`, ожидания `WaitForLog`, `WaitForHostPort`), он заметно моложе реализаций для Java и Go.

```go
package stock_test

import (
	"context"
	"testing"

	"github.com/testcontainers/testcontainers-go"
	"github.com/testcontainers/testcontainers-go/modules/postgres"
)

func TestReserve(t *testing.T) {
	ctx := context.Background()

	ctr, err := postgres.Run(ctx, "postgres:18-alpine",
		postgres.WithDatabase("shop"),
		postgres.WithUsername("app"),
		postgres.WithPassword("secret"),
		postgres.BasicWaitStrategies(),
	)
	testcontainers.CleanupContainer(t, ctr)
	if err != nil {
		t.Fatal(err)
	}

	dsn, err := ctr.ConnectionString(ctx, "sslmode=disable")
	if err != nil {
		t.Fatal(err)
	}

	runReserveScenario(t, dsn)
}
```

В GitLab CI Testcontainers нужен Docker-демон. Вариант с DinD из документации Testcontainers:

```yaml
go-integration:
  stage: test
  image: golang:1.27
  services:
    - name: docker:dind
      command: ["--tls=false"]
  variables:
    DOCKER_HOST: "tcp://docker:2375"
    DOCKER_TLS_CERTDIR: ""
    DOCKER_DRIVER: overlay2
  script:
    - go test ./... -run Integration -v
```

DinD требует привилегированного раннера; проброс сокета хоста (`/var/run/docker.sock`) привилегий не требует, но даёт
джобу контроль над демоном хоста и общие с другими джобами контейнеры. Оба варианта — решение уровня безопасности
раннеров, а не отдельного проекта (см.
[раннеры и сборка образов](../../tools-and-setup/ci-cd/gitlab-ci/runners-and-image-builds/index.md)).

## Типичные ошибки

- SQLite в тестах при PostgreSQL в проде.
- Один транзакционный трейт на все тесты, включая тесты на конкуренцию: они зелёные и ничего не проверяют.
- `sleep()` вместо ожидания события: refresh индекса, доставка сообщения, готовность сервиса.
- Общие ключи Redis, индексы и каталоги при параллельном запуске.
- Мок клиента БД, Redis или Elasticsearch в тесте, названном интеграционным.
- Тест зависит от данных, оставленных соседом, или от сидов, которые меняются.
- Внешний API вызывается из тестов по-настоящему, и набор падает вместе с чужой песочницей.
- Миграции проверяются только накатом на пустую базу.

## Чек-лист

- Тестовая СУБД совпадает с продовой по типу и мажорной версии.
- По умолчанию — откат транзакцией; тесты на блокировки и несколько соединений вынесены в группу с truncate.
- `Http::preventStrayRequests()` включён в базовом `TestCase`.
- Параллельный запуск: база на процесс, префиксы Redis, индексов и каталогов по токену.
- Есть джоб, который накатывает и откатывает миграции; перенос данных покрыт тестом с повторным запуском.
- Хотя бы один тест на сервис идёт через настоящий брокер и настоящий Elasticsearch, если они используются.
- В тестах нет `sleep()`; ожидания — опрос с дедлайном.

## См. также

- [PHP Testing](../php-testing/index.md) — HTTP-тесты, фабрики, фейки Laravel.
- [Тестовые данные](../test-data/index.md), [Flaky-тесты](../flaky-tests/index.md),
  [Contract Testing](../contract-testing/index.md), [Test Strategies](../test-strategies/index.md).
- [Testing and Profiling в Go](../../languages/go/testing-and-profiling/index.md) — `httptest`, `-race`.

## Источники

- [Laravel 13.x: Database Testing](https://laravel.com/docs/13.x/database-testing)
- [Laravel 13.x: Testing — Running Tests in Parallel](https://laravel.com/docs/13.x/testing#running-tests-in-parallel)
- [Laravel 13.x: Dusk — Resetting the Database](https://laravel.com/docs/13.x/dusk) — `DatabaseTruncation`
- [laravel/framework: RefreshDatabase.php](https://github.com/laravel/framework/blob/13.x/src/Illuminate/Foundation/Testing/RefreshDatabase.php)
- [PostgreSQL: Template Databases](https://www.postgresql.org/docs/current/manage-ag-templatedbs.html)
- [SQLite: Datatypes](https://www.sqlite.org/datatype3.html)
- [Testcontainers for Go: PostgreSQL module](https://golang.testcontainers.org/modules/postgres/)
- [Testcontainers: GitLab CI](https://golang.testcontainers.org/system_requirements/ci/gitlab_ci/)
- [testcontainers-php](https://github.com/testcontainers/testcontainers-php)
- [GitLab CI: Services](https://docs.gitlab.com/ci/services/)
