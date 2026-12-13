# API Versioning

Версионирование отвечает на вопрос, как менять API, когда у него есть клиенты, которых нельзя обновить одновременно
с сервером: мобильные приложения прошлых версий, интеграции продавцов, соседние сервисы со своим графиком выката.
Основной приём — не выпускать новые версии, пока можно обойтись совместимыми изменениями; новая версия нужна только
для несовместимых. Страница описывает, что считать несовместимым, где указывать версию, как версии живут в коде
Laravel, как объявлять и выводить версию из эксплуатации и как проверять совместимость в CI.

Сверено с RFC 9745, RFC 8594, документацией Stripe API (версия `2026-11-18.endive`), oasdiff 1.43 (декабрь 2026).
Код и конфигурация на странице не запускались.

## Что такое breaking change

Изменение ломающее, если корректно написанный клиент прежней версии после него перестаёт работать или начинает
работать иначе.

| Изменение | Ломает | Почему |
| --- | --- | --- |
| Удаление или переименование поля ответа | Да | Клиент читает отсутствующее поле |
| Смена типа поля (`"total": 1500` → `"total": "1500.00"`) | Да | Строгая десериализация падает |
| Поле ответа стало `null` или может отсутствовать | Да | Клиент не проверял на `null` |
| Новое значение enum в ответе | Да, для строгих клиентов | `switch` без ветки по умолчанию, типизированные SDK |
| Удаление значения enum из запроса | Да | Прежний запрос отклоняется |
| Новый обязательный параметр или поле запроса | Да | Прежний запрос не проходит валидацию |
| Ужесточение валидации (длина, формат, диапазон) | Да | Ранее принимавшиеся данные отклоняются |
| Смена кода ответа или формата ошибки | Да | Клиент ветвится по коду и разбирает тело |
| Смена умолчаний (сортировка, размер страницы, фильтр) | Да | Тот же запрос возвращает другое |
| Удаление эндпоинта или смена пути, метода | Да | 404 или 405 |
| Смена смысла поля при том же имени и типе | Да | Самый опасный случай: ничего не падает, данные неверны |
| Новый эндпоинт | Нет | Прежние клиенты его не вызывают |
| Новое необязательное поле или параметр запроса | Нет | Прежние запросы валидны |
| Новое поле в ответе | Нет, при терпимом клиенте | Неизвестное поле игнорируется |
| Ослабление валидации | Нет | Прежние запросы валидны |

Две оговорки. Строки про новое поле и новое значение enum верны только для клиентов, написанных по правилу
tolerant reader: неизвестные поля игнорировать, неизвестные значения enum обрабатывать веткой по умолчанию, не
полагаться на порядок полей и элементов без явной сортировки. Это требование записывают в документацию API, а
свои SDK генерируют с нестрогой десериализацией. Вторая оговорка — закон Хайрама: при достаточном числе клиентов
кто-нибудь зависит от любого наблюдаемого поведения, включая недокументированное (порядок без `sort`, текст
ошибки, время ответа).

## Развитие без новой версии

- Добавлять, а не менять: новое поле рядом со старым (`price` остаётся, появляется `price_amount` с валютой),
  старое помечается устаревшим и живёт до конца срока поддержки.
- Новое поведение включать необязательным параметром (`?include=offers`, `?expand=merchant`), умолчание не трогать.
- Новые значения enum вводить после предупреждения клиентов либо только для тех, кто явно их запросил.
- Изменение смысла оформлять новым полем или новым ресурсом, а не правкой существующего.

Версия нужна, когда совместимый путь стоит дороже: меняется модель ресурса, схема авторизации, формат ошибок
целиком.

## Где указывать версию

| Способ | Пример | Плюсы | Минусы |
| --- | --- | --- | --- |
| [Путь](url-versioning/index.md) | `GET /api/v2/orders` | Видно в логах, маршрутизации и метриках; кэшируется без `Vary` | Версия меняется для всего API сразу |
| [Заголовок](header-versioning/index.md) | `API-Version: 2` | URL ресурса стабилен; версию можно закрепить за клиентом | Не видно в URL; нужен `Vary`; легко забыть |
| [Тип содержимого](content-negotiation/index.md) | `Accept: application/vnd.example.v2+json` | Версия у представления, а не у API | Сложнее всего для клиентов и инструментов |
| Дата в заголовке | `Stripe-Version: 2026-11-18.endive` | Мелкие шаги, версия закрепляется за клиентом | Нужна инфраструктура преобразований |

Для публичного API с внешними интеграторами разумный выбор по умолчанию — версия в пути: её проще объяснить,
отследить и отключить. Заголовок выбирают, когда версий ожидается много и они меняются часто.

### Версии по датам

Stripe обозначает версию датой выпуска. Запрос без заголовка обрабатывается в версии, закреплённой за аккаунтом;
заголовок переопределяет её на один запрос:

```http
POST /v1/payment_intents HTTP/1.1
Host: api.stripe.com
Stripe-Version: 2026-11-18.endive
```

С выпуска `2024-09-30.acacia` действует схема: ежемесячные версии без ломающих изменений и два раза в год — новый
именованный выпуск (acacia, basil и далее), который начинается с версии с ломающими изменениями. Обновиться до
ежемесячной версии можно без правок кода, переход на новый именованный выпуск может их потребовать. События
вебхуков формируются в версии, заданной для конкретного endpoint или аккаунта.

Модель переносится на собственный API, если соблюдены условия: текущая версия кода одна; каждое ломающее изменение
оформлено как отдельное преобразование «из новой формы в старую»; ответ для клиента со старой версией проходит
цепочку таких преобразований назад. Цена — каждое изменение обязано иметь обратимое преобразование, и их цепочка
растёт. Для API с десятком интеграторов это избыточно.

## Версии в коде Laravel

Копировать контроллеры и сервисы под каждую версию — путь к двум расходящимся реализациям. Версия — свойство
HTTP-слоя: различаются маршруты, классы запросов и ресурсы (трансформеры), доменная логика одна.

```php
<?php

use Illuminate\Foundation\Application;
use Illuminate\Support\Facades\Route;

return Application::configure(basePath: dirname(__DIR__))
    ->withRouting(
        commands: __DIR__.'/../routes/console.php',
        then: function (): void {
            Route::middleware('api')->prefix('api/v1')->name('v1.')->group(base_path('routes/api_v1.php'));
            Route::middleware('api')->prefix('api/v2')->name('v2.')->group(base_path('routes/api_v2.php'));
        },
    )
    ->create();
```

```text
app/Http/
├── Controllers/Api/V1/OrderController.php
├── Controllers/Api/V2/OrderController.php
├── Requests/Api/V2/StoreOrderRequest.php
└── Resources/
    ├── V1/OrderResource.php
    └── V2/OrderResource.php
```

Контроллеры обеих версий тонкие и вызывают один и тот же сервис; разница — в ресурсе:

```php
<?php

declare(strict_types=1);

namespace App\Http\Resources\V1;

use Illuminate\Http\Request;
use Illuminate\Http\Resources\Json\JsonResource;

final class OrderResource extends JsonResource
{
    /**
     * @return array<string, mixed>
     */
    public function toArray(Request $request): array
    {
        return [
            'id' => $this->id,
            'status' => $this->status->legacyValue(),
            'total' => $this->total->amount,
        ];
    }
}
```

```php
<?php

declare(strict_types=1);

namespace App\Http\Resources\V2;

use Illuminate\Http\Request;
use Illuminate\Http\Resources\Json\JsonResource;

final class OrderResource extends JsonResource
{
    /**
     * @return array<string, mixed>
     */
    public function toArray(Request $request): array
    {
        return [
            'id' => $this->id,
            'status' => $this->status->value,
            'total' => ['amount' => $this->total->amount, 'currency' => $this->total->currency],
        ];
    }
}
```

Правила, которые удерживают стоимость поддержки:

- Эндпоинт без изменений во второй версии указывает на тот же контроллер, а не на копию.
- Старая версия выражается через новую модель (`legacyValue()` в примере), а не наоборот: при удалении версии
  удаляется слой совместимости, ядро не трогается.
- На каждую поддерживаемую версию есть контрактные тесты; без них старая версия ломается при рефакторинге.
- Одновременно живут две версии, третья появляется только после отключения первой.

## Deprecation и Sunset

Два заголовка сообщают клиенту о судьбе эндпоинта прямо в ответах.

| Заголовок | Документ | Значение | Формат |
| --- | --- | --- | --- |
| `Deprecation` | RFC 9745 (Standards Track) | С какого момента ресурс считается устаревшим | Дата Structured Fields: `@` и Unix-время |
| `Sunset` | RFC 8594 (Informational) | Когда ресурс перестанет отвечать | HTTP-дата |

```http
HTTP/1.1 200 OK
Deprecation: @1782864000
Sunset: Thu, 01 Jul 2027 00:00:00 GMT
Link: <https://developers.example.kz/api/migration/v2>; rel="deprecation"; type="text/html",
      <https://developers.example.kz/api/sunset-policy>; rel="sunset"; type="text/html"
```

- Устаревание не меняет поведения ресурса: он работает как прежде, заголовок только информирует. Дата в
  `Deprecation` может быть в будущем.
- Момент `Sunset` не может быть раньше момента `Deprecation`.
- После даты `Sunset` RFC 8594 не предписывает конкретный ответ: вероятны ошибки 4xx, возможны перенаправления.
  На практике отвечают `410 Gone` с телом, указывающим на замену.
- Ссылки `rel="deprecation"` и `rel="sunset"` ведут на руководство по миграции и политику вывода.

Middleware, который помечает все маршруты версии:

```php
<?php

declare(strict_types=1);

namespace App\Http\Middleware;

use Carbon\CarbonImmutable;
use Closure;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;

final class MarkDeprecated
{
    public function handle(Request $request, Closure $next, string $deprecatedAt, string $sunsetAt): Response
    {
        $response = $next($request);
        $deprecation = CarbonImmutable::parse($deprecatedAt, 'UTC');
        $sunset = CarbonImmutable::parse($sunsetAt, 'UTC');

        $response->headers->set('Deprecation', '@'.$deprecation->getTimestamp());
        $response->headers->set('Sunset', $sunset->toRfc7231String());
        $response->headers->set(
            'Link',
            '<'.config('api.migration_guide_url').'>; rel="deprecation"; type="text/html"',
            false,
        );

        return $response;
    }
}
```

```php
<?php

use App\Http\Middleware\MarkDeprecated;
use Illuminate\Support\Facades\Route;

Route::middleware(['api', MarkDeprecated::class.':2026-07-01,2027-07-01'])
    ->prefix('api/v1')
    ->group(base_path('routes/api_v1.php'));
```

В спецификации OpenAPI те же сведения выражают полем `deprecated: true` у операции, параметра или свойства схемы;
срок удаления oasdiff читает из расширения `x-sunset`.

## Проверка совместимости в CI

Список ломающих изменений из таблицы выше проверяется автоматически: oasdiff сравнивает две спецификации OpenAPI
и классифицирует различия. `ERR` — определённо ломающее, `WARN` — нельзя подтвердить по спецификации, `INFO` —
совместимое. Команда `breaking` показывает `ERR` и `WARN`, `changelog` — все три уровня.

```yaml
openapi:base:
  stage: lint
  image:
    name: alpine/git:latest
    entrypoint: [""]
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
      changes:
        - docs/openapi.yaml
  script:
    - git fetch origin "$CI_MERGE_REQUEST_TARGET_BRANCH_NAME"
    - git show FETCH_HEAD:docs/openapi.yaml > openapi.base.yaml
  artifacts:
    paths:
      - openapi.base.yaml
    expire_in: 1 hour

openapi:breaking:
  stage: lint
  image:
    name: tufin/oasdiff:latest
    entrypoint: [""]
  needs: ["openapi:base"]
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
      changes:
        - docs/openapi.yaml
  script:
    - oasdiff breaking openapi.base.yaml docs/openapi.yaml --fail-on ERR --format junit > oasdiff.xml
  artifacts:
    when: always
    reports:
      junit: oasdiff.xml
```

- `--fail-on ERR` завершает задание кодом 1 при ломающем изменении; `--fail-on WARN` — ещё и при предупреждениях.
- Формат `junit` показывает изменения во вкладке тестов merge request.
- Осознанное ломающее изменение пропускают через файл исключений (`--err-ignore`, `--warn-ignore`), который
  попадает в ревью вместе с изменением.
- Удаление операции не считается ломающим, если она помечена `deprecated: true` и дата `x-sunset` (RFC 3339)
  наступила; удаление раньше этой даты — ошибка. Минимальный срок между пометкой и удалением задают флаги
  `--deprecation-days-stable` и `--deprecation-days-beta`.
- В рабочем конвейере теги образов закрепляют на конкретной версии вместо `latest`.

Проверка работает настолько, насколько спецификация соответствует коду. Если она пишется руками, нужны ещё тесты,
сверяющие ответы с ней, — см. [contract testing](../../../testing/contract-testing/index.md) и
[документацию API](../documentation/index.md). Смену смысла поля при том же типе diff не увидит.

## Вывод версии из эксплуатации

| Шаг | Что делается | Критерий перехода |
| --- | --- | --- |
| 1. Объявление | Changelog, письмо интеграторам, руководство по миграции, `deprecated` в спецификации | Новая версия покрывает все сценарии старой |
| 2. Пометка | `Deprecation`, `Sunset`, `Link` во всех ответах старой версии | Заголовки видны в ответах |
| 3. Наблюдение | Метрика запросов по версии и клиенту (ключ API, `User-Agent`, версия приложения) | Известен поимённый список оставшихся клиентов |
| 4. Работа с клиентами | Адресные обращения к тем, кто остался; запрет выдачи новых ключей для старой версии | Трафик старой версии падает |
| 5. Плановые отключения | Короткие окна, когда старая версия отвечает ошибкой, объявленные заранее | Проявились клиенты, не читающие рассылку |
| 6. Отключение | `410 Gone` с Problem Details и ссылкой на миграцию | Трафик ниже порога или наступила дата `Sunset` |
| 7. Удаление кода | Маршруты, ресурсы, тесты, слой совместимости | 410 отдавался достаточно долго |

Срок между объявлением и отключением определяют самые медленные клиенты. Для внешних интеграторов это месяцы
(обычно от шести), для мобильного приложения — время, за которое доля старых сборок падает до приемлемой, с
механизмом принудительного обновления в запасе. Срок фиксируют в политике, а не определяют каждый раз заново.

Метрика из шага 3 — условие всего процесса. Без счётчика запросов с метками версии и клиента отключение
превращается в угадывание.

## Типичные ошибки

- Новая версия на каждое изменение: через год живут пять версий, и ни одну нельзя отключить.
- Версия без даты окончания поддержки: `v1` остаётся навсегда.
- Ломающее изменение внутри версии «потому что поле никто не использует» — без данных о том, кто его читает.
- Копирование контроллеров и сервисов: исправление ошибки попадает только в одну версию.
- Строгая десериализация в собственных клиентах: любое новое поле роняет мобильное приложение.
- Минорные версии в пути (`/v1.2/`): совместимые изменения версии не требуют, несовместимым нужна новая мажорная.
- Версия API привязана к версии релиза приложения: номера растут, хотя контракт не менялся.
- События шины и вебхуки забыты: у них тот же контракт и те же правила совместимости, см.
  [AsyncAPI](../async-api/index.md).

## См. также

- [URL versioning](url-versioning/index.md), [Header versioning](header-versioning/index.md),
  [Content negotiation](content-negotiation/index.md) — механика каждого способа.
- [API Documentation](../documentation/index.md) — спецификация OpenAPI, из которой считается diff.
- [Contract Testing](../../../testing/contract-testing/index.md) — проверка, что реализация соответствует контракту.
- [REST](../../rest/index.md), [HTTP](../../http/index.md).
- [GitLab CI: конвейер Laravel](../../../tools-and-setup/ci-cd/gitlab-ci/laravel-pipeline/index.md).

## Источники

- [RFC 9745: The Deprecation HTTP Response Header Field](https://www.rfc-editor.org/rfc/rfc9745)
- [RFC 8594: The Sunset HTTP Header Field](https://www.rfc-editor.org/rfc/rfc8594)
- [RFC 9651: Structured Field Values for HTTP](https://www.rfc-editor.org/rfc/rfc9651)
- [Stripe API: Versioning](https://docs.stripe.com/api/versioning)
- [oasdiff: Breaking changes](https://github.com/oasdiff/oasdiff/blob/main/docs/BREAKING-CHANGES.md),
  [Deprecation](https://github.com/oasdiff/oasdiff/blob/main/docs/DEPRECATION.md)
- [Laravel 13.x: Routing](https://laravel.com/docs/13.x/routing), [Eloquent: API Resources](https://laravel.com/docs/13.x/eloquent-resources)
