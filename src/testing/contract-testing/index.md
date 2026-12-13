# Contract Testing

Контрактный тест проверяет одну вещь: две стороны одинаково понимают формат обмена — HTTP-запрос и ответ либо
сообщение шины. Каждая сторона проверяется отдельно, в своём конвейере, без поднятия второй. Это замена сквозным
тестам между сервисами: те ловят расхождение формата поздно, медленно и требуют общего стенда.

Контракт не проверяет бизнес-логику провайдера. «Заказ с пустой корзиной отклоняется» — функциональный тест
провайдера; «ответ на создание заказа содержит `id` строкой и `status` из известного набора» — контракт.

Сверено с документацией Pact и pact-php 10 (декабрь 2026). Код на странице не запускался.

## Три подхода

| | Consumer-driven (Pact) | Provider-driven (схема) | Bi-directional |
| --- | --- | --- | --- |
| Кто описывает контракт | Потребитель: что он реально использует | Провайдер: OpenAPI, AsyncAPI, JSON Schema | Обе стороны независимо |
| Что проверяется | Провайдер воспроизводит каждое ожидание потребителя | Ответы провайдера соответствуют схеме; потребитель строится по схеме | Ожидания потребителя — подмножество схемы провайдера |
| Видно ли, кто какое поле использует | Да | Нет | Да |
| Нагрузка на провайдера | Тесты с состояниями под каждого потребителя | Только соответствие своей схеме | Только соответствие своей схеме |
| Когда подходит | Свои сервисы, известные потребители | Публичный API, много неизвестных потребителей | Провайдер не готов запускать чужие ожидания |

## Consumer-driven: как работает Pact

1. Тест потребителя запускает его настоящий HTTP-клиент против мок-сервера Pact и описывает ожидание: запрос и
   минимально необходимый ответ. Из прошедших тестов получается файл контракта (pact).
2. Потребитель публикует pact в Pact Broker с версией (хеш коммита) и веткой.
3. Конвейер провайдера забирает контракты из брокера, воспроизводит каждый запрос против поднятого провайдера и
   сравнивает ответы. Результат публикуется в брокер.
4. Перед выкатом любая сторона спрашивает брокер, совместима ли её версия с тем, что сейчас в окружении, —
   `can-i-deploy`. После выката сообщает брокеру, что версия развёрнута, — `record-deployment`.

Брокер хранит матрицу: какая версия потребителя с какой версией провайдера проверена и с каким результатом. Именно
она делает возможными независимые выкаты; файл контракта, скопированный в репозиторий провайдера, матрицы не даёт.

### Тест потребителя

Сервис заказов читает оффер из каталога. Из всего ответа каталога ему нужны три поля — только они и входят в
контракт.

```php
<?php

declare(strict_types=1);

namespace Tests\Contract;

use App\Catalog\CatalogClient;
use PhpPact\Consumer\InteractionBuilder;
use PhpPact\Consumer\Matcher\Matcher;
use PhpPact\Consumer\Model\ConsumerRequest;
use PhpPact\Consumer\Model\ProviderResponse;
use PhpPact\Standalone\MockService\MockServerConfig;
use PHPUnit\Framework\TestCase;

final class CatalogOfferContractTest extends TestCase
{
    public function test_it_reads_offer_price_and_stock(): void
    {
        $matcher = new Matcher();

        $request = (new ConsumerRequest())
            ->setMethod('GET')
            ->setPath('/api/offers/501')
            ->addHeader('Accept', 'application/json');

        $response = (new ProviderResponse())
            ->setStatus(200)
            ->addHeader('Content-Type', 'application/json')
            ->setBody([
                'data' => [
                    'id' => $matcher->like(501),
                    'price' => $matcher->like(12500),
                    'stock' => $matcher->like(3),
                ],
            ]);

        $config = (new MockServerConfig())
            ->setConsumer('orders')
            ->setProvider('catalog')
            ->setPactDir(__DIR__ . '/../../pacts');

        $builder = new InteractionBuilder($config);
        $builder
            ->given('offer 501 exists with stock')
            ->uponReceiving('a request for offer 501')
            ->with($request)
            ->willRespondWith($response);

        $offer = (new CatalogClient((string) $config->getBaseUri()))->offer(501);

        $this->assertTrue($builder->verify());
        $this->assertSame(12500, $offer->price);
        $this->assertSame(3, $offer->stock);
    }
}
```

- `willRespondWith()` вызывается последним: он регистрирует взаимодействие и запускает мок-сервер.
- Матчеры (`like`, `eachLike`, `regex`) фиксируют тип и форму, а не значение. Контракт с точными значениями ломается
  от любого изменения данных провайдера.
- В контракт попадает только то, что потребитель читает. Поле, которое он не использует, провайдер может менять
  свободно — это и есть польза подхода.
- `given()` — состояние провайдера: строка, по которой провайдер перед проверкой подготовит данные.
- pact-php 10 работает через FFI: нужно расширение `ffi` с `ffi.enable=true`.

### Проверка на стороне провайдера

```php
<?php

declare(strict_types=1);

namespace Tests\Contract;

use GuzzleHttp\Psr7\Uri;
use PhpPact\Standalone\ProviderVerifier\Model\VerifierConfig;
use PhpPact\Standalone\ProviderVerifier\Verifier;
use PHPUnit\Framework\TestCase;

final class CatalogProviderTest extends TestCase
{
    public function test_it_honours_consumer_contracts(): void
    {
        $config = new VerifierConfig();
        $config->getProviderInfo()
            ->setName('catalog')
            ->setHost('localhost')
            ->setPort(8000);
        $config->getProviderState()
            ->setStateChangeUrl(new Uri('http://localhost:8000/_pact/provider-states'));

        $verifier = new Verifier($config);
        $verifier->addFile(__DIR__ . '/../../pacts/orders-catalog.json');

        $this->assertTrue($verifier->verify());
    }
}
```

Провайдер поднят как настоящий процесс с тестовой базой. Эндпоинт смены состояния доступен только в тестовом
окружении: получает строку из `given()` и создаёт данные фабриками (`offer 501 exists with stock` → оффер с
остатком). В конвейере контракты берут из брокера, а не из файла, и публикуют туда результат проверки.

### Брокер и выкат

```yaml
contract-publish:
  stage: test
  image: pactfoundation/pact-cli:latest
  script:
    - pact-broker publish ./pacts --consumer-app-version $CI_COMMIT_SHA --branch $CI_COMMIT_REF_NAME

can-i-deploy:
  stage: pre-deploy
  image: pactfoundation/pact-cli:latest
  script:
    - pact-broker can-i-deploy --pacticipant orders --version $CI_COMMIT_SHA --to-environment production

record-deployment:
  stage: post-deploy
  image: pactfoundation/pact-cli:latest
  script:
    - pact-broker record-deployment --pacticipant orders --version $CI_COMMIT_SHA --environment production
```

- Адрес и токен брокера команды берут из переменных CI `PACT_BROKER_BASE_URL` и `PACT_BROKER_TOKEN`; без них нужен
  явный `--broker-base-url`.
- `can-i-deploy` возвращает 0, если версия совместима со всем, что развёрнуто в окружении, и 1 — если нет или
  проверки ещё не было.
- Публикация нового контракта вебхуком брокера запускает конвейер проверки у провайдера — иначе потребитель ждёт
  следующего коммита провайдера.
- Новое ожидание не должно ломать основную ветку провайдера: для этого в Pact есть pending-контракты — непройденное
  новое ожидание не роняет сборку провайдера, но и `can-i-deploy` потребителю не разрешает выкат.

## Контракты сообщений шины

Для сервисов, которые обмениваются событиями через RabbitMQ, асинхронный контракт важнее HTTP-контракта: сообщение
переживает выкат, лежит в очереди и может быть прочитано версией потребителя, которой на момент публикации не
существовало. Сквозным тестом это не закрыть.

### Message pact

Pact не знает о брокере сообщений и проверяет не транспорт, а две функции:

- у потребителя — обработчик, принимающий тело сообщения (порт), без кода чтения из очереди (адаптера);
- у провайдера — функцию, формирующую сообщение, без кода публикации.

```php
<?php

declare(strict_types=1);

namespace Tests\Contract;

use App\Bus\Handlers\ReleaseReserveOnOrderCancelled;
use PhpPact\Config\PactConfig;
use PhpPact\Consumer\MessageBuilder;
use Tests\TestCase;

final class OrderCancelledMessageTest extends TestCase
{
    public function test_it_handles_order_cancelled(): void
    {
        $config = (new PactConfig())
            ->setConsumer('stock')
            ->setProvider('orders')
            ->setPactDir(__DIR__ . '/../../pacts');

        $builder = new MessageBuilder($config);
        $builder
            ->given('order 9001 is cancelled')
            ->expectsToReceive('order.cancelled event')
            ->withMetadata(['routing_key' => 'order.cancelled', 'content_type' => 'application/json'])
            ->withContent([
                'event_id' => '0b0e6c3a-51f0-4a5e-9d5e-0d5f0f6f3c11',
                'order_id' => 9001,
                'items' => [['offer_id' => 501, 'quantity' => 2]],
            ]);

        $builder->setCallback(function (string $message): void {
            $body = json_decode($message, true, flags: JSON_THROW_ON_ERROR)['contents'];
            app(ReleaseReserveOnOrderCancelled::class)->handle($body);
        });

        $this->assertTrue($builder->verify());
    }
}
```

На стороне провайдера верификатор Pact запрашивает сообщение по описанию (`order.cancelled event`) у тестового
HTTP-эндпоинта, который вызывает настоящий формирователь события, и сверяет результат с контрактом.

### Схемы событий и реестр

Более лёгкий вариант, достаточный для большинства шин: схема события — артефакт с версией, на который ссылаются
обе стороны.

- Схемы (JSON Schema или документ AsyncAPI) лежат в общем пакете или репозитории: `order.paid.v1.json`.
- Тест издателя проверяет реальное сформированное сообщение по схеме.
- Тест потребителя прогоняет обработчик на примерах из той же схемы, включая сообщение с неизвестным полем.
- Конвейер репозитория схем проверяет совместимость изменения с предыдущей версией.

```php
<?php

declare(strict_types=1);

use App\Bus\Events\OrderPaidMessage;
use App\Orders\Order;
use Opis\JsonSchema\Validator;

it('produces order.paid matching the published schema', function () {
    $order = Order::factory()->paid()->hasItems(2)->create();

    $payload = json_decode(json_encode(OrderPaidMessage::fromOrder($order), JSON_THROW_ON_ERROR));

    $validator = new Validator();
    $validator->resolver()->registerPrefix('https://schemas.example.com/events/', base_path('contracts/events'));
    $result = $validator->validate($payload, 'https://schemas.example.com/events/order.paid.v1.json');

    expect($result->isValid())->toBeTrue();
});
```

Правила эволюции события:

| Изменение | Совместимо | Как делать |
| --- | --- | --- |
| Добавить необязательное поле | Да | Потребители игнорируют неизвестные поля (tolerant reader) |
| Добавить обязательное поле | Нет для старых сообщений в очереди | Сначала необязательное, после выката всех издателей — обязательное |
| Удалить или переименовать поле | Нет | Новое поле рядом, перевод потребителей, затем удаление |
| Сменить тип или смысл поля | Нет | Новая версия события (`order.paid.v2`) и параллельная публикация на время перехода |
| Добавить значение в enum | Нет для строгих потребителей | Потребитель обязан иметь ветку для неизвестного значения |

Схема с `additionalProperties: false` у потребителя превращает добавление поля в поломку; на стороне издателя тот
же запрет полезен — он не даёт случайно отправить лишнее.

Реестр схем (schema registry) автоматизирует то же самое: издатель регистрирует схему, реестр отклоняет
несовместимую версию по заданному режиму (backward, forward, full), сообщение несёт идентификатор схемы. В
экосистеме Kafka это стандартный компонент; для RabbitMQ готового нет, и роль реестра выполняет репозиторий схем с
проверкой совместимости в CI.

## Provider-driven: контракт — OpenAPI

Спецификация OpenAPI становится контрактом, когда её соответствие реализации проверяется автоматически, а не
поддерживается вручную.

- **Провайдер.** Feature-тесты сверяют каждый запрос и ответ со спецификацией. В Laravel это делает, например,
  пакет `hotmeteor/spectator`:

```php
<?php

declare(strict_types=1);

use App\Models\User;
use Spectator\Spectator;

beforeEach(fn () => Spectator::using('marketplace.v1.yaml'));

it('creates an order according to the spec', function () {
    $this->actingAs(User::factory()->create())
        ->postJson('/api/orders', ['items' => [['offer_id' => 501, 'quantity' => 1]]])
        ->assertValidRequest()
        ->assertValidResponse(201);
});

it('documents the validation error', function () {
    $this->actingAs(User::factory()->create())
        ->postJson('/api/orders', ['items' => []])
        ->assertValidResponse(422);
});
```

- **Ломающие изменения.** Джоб сравнивает спецификацию ветки с основной и падает на удалении поля, ужесточении
  типа, новом обязательном параметре (инструменты класса `oasdiff`).
- **Потребитель.** Клиент и фейки строятся по той же спецификации: ответы для `Http::fake()` проверяются по схеме,
  иначе фейк расходится с реальностью незаметно.
- **Генерация проверок.** Schemathesis строит запросы по схеме и ищет ответы, которые ей противоречат, — это
  [property-based](../property-based/index.md) тест API.

Ограничение подхода: схема описывает, что провайдер отдаёт, но не что потребители используют. Безопасно ли удалить
поле, по ней узнать нельзя — только consumer-driven контракт или логи обращений.

## Bi-directional

Провайдер публикует OpenAPI и доказательство, что реализация ей соответствует (результаты своих тестов).
Потребитель публикует pact, полученный из своих тестов с любым мок-инструментом. Брокер сравнивает статически:
каждое ожидание потребителя должно укладываться в схему провайдера. Провайдеру не нужно запускать чужие
взаимодействия и поддерживать состояния. Цена — более слабая гарантия: сравниваются документы, а не поведение; и
это функция коммерческого PactFlow, в открытом Pact Broker её нет.

## Что выбрать

- Два-три своих сервиса с HTTP между ними, команды готовы поддерживать брокер: Pact consumer-driven.
- События в шине: схемы с версиями и проверкой совместимости в CI — минимум; message pact — когда нужно знать, кто
  какие поля читает.
- API для фронтенда, мобильного приложения, партнёров: OpenAPI как контракт, проверка ответов по схеме, детектор
  ломающих изменений.
- Один сервис и один потребитель в одном репозитории: контрактные тесты избыточны, хватает feature-тестов.

## Типичные ошибки

- Контракт с точными значениями вместо матчеров.
- Потребитель описывает весь ответ провайдера, а не то, что читает.
- Контрактом проверяют бизнес-правила: десятки взаимодействий на каждую ветку логики провайдера.
- Файл контракта копируют между репозиториями; `can-i-deploy` не используется, и совместимость версий никто не знает.
- Состояния провайдера зависят от общих сидов, и проверка нестабильна.
- Спецификация OpenAPI пишется отдельно от кода и не сверяется с ответами.
- У событий нет версии; потребитель падает на неизвестном поле или значении enum.
- Проверяется только издатель: сообщение соответствует схеме, а обработчик на нём не запускался.

## Чек-лист

- Для каждой границы между сервисами выбран подход и записан владелец контракта.
- Контракты версионируются хешем коммита; выкат закрыт `can-i-deploy`.
- Матчеры по типу; в контракте только используемые поля.
- У каждого события шины есть схема, версия и тесты с обеих сторон.
- Изменение схемы проверяется на совместимость до слияния.
- Потребители терпимы к неизвестным полям и значениям.
- Фейки внешних API проверяются по той же схеме, что и провайдер.

## См. также

- [Integration Testing](../integration-testing/index.md) — тесты с настоящим брокером.
- [Mocking](../mocking/index.md) — почему мок чужого API без контракта ничего не гарантирует.
- [API versioning](../../web-development/api-design/versioning/index.md) и
  [documentation](../../web-development/api-design/documentation/index.md).
- [Идемпотентный потребитель](../../distributed-systems/distributed-transactions/idempotent-consumer/index.md).

## Источники

- [Pact: How Pact works](https://docs.pact.io/getting_started/how_pact_works)
- [Pact Broker: Can I Deploy](https://docs.pact.io/pact_broker/can_i_deploy)
- [Pact: Pending pacts](https://docs.pact.io/pact_broker/advanced_topics/pending_pacts)
- [pact-php](https://github.com/pact-foundation/pact-php)
- [PactFlow: Bi-Directional Contract Testing](https://docs.pactflow.io/docs/bi-directional-contract-testing)
- [Martin Fowler: Consumer-Driven Contracts](https://martinfowler.com/articles/consumerDrivenContracts.html)
- [AsyncAPI Specification](https://www.asyncapi.com/docs/reference/specification/latest)
- [Confluent Schema Registry: Schema Evolution and Compatibility](https://docs.confluent.io/platform/current/schema-registry/fundamentals/schema-evolution.html)
- [hotmeteor/spectator](https://github.com/hotmeteor/spectator)
- [oasdiff](https://github.com/oasdiff/oasdiff), [Schemathesis](https://schemathesis.readthedocs.io/)
