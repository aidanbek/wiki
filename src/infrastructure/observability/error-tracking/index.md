# Error Tracking (Sentry)

Класс инструментов, который собирает исключения приложения вместе с контекстом и группирует их в задачи. Логи
отвечают на вопрос «что писал сервис», error tracker — «какие у нас есть ошибки, сколько раз каждая случилась, в каком
релизе появилась и кого задела». Разобрано на примере Sentry; примеры SDK — для PHP и Laravel по документации на
декабрь 2026 года.

## Чем отличается от логов и метрик

- [Метрика](../metrics/index.md) скажет, что доля ошибок выросла. [Лог](../logging/index.md) покажет строки с
  ошибками. Error tracker сворачивает десять тысяч одинаковых исключений в одну запись со счётчиком, первым и
  последним появлением, stack trace и состоянием «новая / в работе / исправлена».
- Единица работы — issue, а не строка. У неё есть владелец и жизненный цикл, поэтому поток ошибок можно разбирать как
  очередь задач.
- Алерт «доля 5xx выше порога» остаётся в [Alertmanager](../alerting/alertmanager/index.md): error tracker видит
  только то, что SDK успел отправить, и не видит отказов до приложения (балансировщик, сеть, убитый процесс).

## Event, issue, fingerprint

- Event — одно событие: исключение или сообщение со stack trace, тегами, контекстом запроса, breadcrumbs.
- Fingerprint — ключ группировки, есть у каждого события.
- Issue — все события с одним fingerprint.

Как Sentry вычисляет fingerprint, по порядку: явно заданный fingerprint → stack trace → тип и сообщение исключения →
текст сообщения. В stack trace учитываются только кадры, которые SDK пометил как код приложения (in-app), поэтому
различия во внутренностях фреймворка не дробят issue.

Типичные сбои группировки и что с ними делать:

| Симптом | Причина | Решение |
|---|---|---|
| Одна ошибка размазана по сотням issue | группировка упала до сообщения, а в нём id или время | fingerprint rule по типу исключения; убрать переменные части из текста |
| Разные ошибки склеены в одну issue | общий обработчик или обёртка даёт одинаковый stack trace | правило с `{{ default }}` и дополнительным признаком |
| Issue раздвоилась после рефакторинга | изменился stack trace | merge двух issue вручную |
| Ошибка внешнего сервиса плодит issue на каждый вызывающий метод | stack trace разный, причина одна | fingerprint rule по типу исключения |

Fingerprint rules задаются в настройках проекта и действуют только на новые события. Формат —
`matcher:выражение -> значения`; первое подошедшее правило выигрывает:

```text
error.type:ConnectionTimeoutException -> upstream-timeout
error.value:"connection error (code: *)" -> connection-error
stack.function:"query_database" -> {{ default }}, {{ transaction }}
tags.server_name:"canary-*" -> canary-events
```

Первые два правила склеивают события в одну issue по типу или шаблону сообщения. Третье, наоборот, дробит:
`{{ default }}` оставляет обычную группировку, а `{{ transaction }}` добавляет к ней имя маршрута. Способы настройки
от простого к сложному: merge существующих issue, fingerprint rules, stack trace rules, fingerprint из кода через SDK.

## Release и environment

`release` и `environment` — два тега, без которых трекер превращается в свалку.

- Environment разделяет production, staging и локальные запуски. В Laravel SDK при пустом значении берётся окружение
  приложения; DSN для локальной разработки и тестов оставляют пустым, и SDK ничего не шлёт.
- Release — идентификатор сборки (версия или хеш коммита), один и тот же в SDK и в CI. SDK читает его из опции
  `release` или переменной `SENTRY_RELEASE`.

Что даёт release:

- У issue видно, в каком релизе она появилась впервые.
- Статус «Resolved in next release»: issue закрыта, события из старых релизов считаются ожидаемым шумом, а появление
  в более новом релизе переводит её в Regressed.
- С подключённым репозиторием — suspect commits и автоматическое закрытие issue по её id в сообщении коммита.
- Отметка о деплое создаётся из CI командой вида `sentry release deploy <org>/<version> <environment>`.

Без release любая закрытая issue переоткрывается первым же событием от ещё не обновлённого pod'а.

## Breadcrumbs и контекст

Breadcrumbs — след событий перед ошибкой: до 100 последних записей (`max_breadcrumbs`). Laravel SDK пишет их сам;
поведение задаётся ключами `breadcrumbs.*` в `config/sentry.php`:

| Ключ | По умолчанию | Что пишется |
|---|---|---|
| `logs` | `true` | записи логгера |
| `sql_queries` | `true` | SQL-запросы |
| `sql_bindings` | `false` | значения параметров запросов |
| `cache` | `true` | обращения к кэшу |
| `queue_info` | `true` | данные о задаче очереди |
| `command_info` | `true` | данные о консольной команде |
| `http_client_requests` | `true` | исходящие HTTP-запросы |
| `notifications` | `true` | отправленные уведомления |

`sql_bindings` выключены не случайно: в параметрах запросов лежат e-mail, телефоны и токены.

Свои записи добавляются вручную:

```php
\Sentry\addBreadcrumb(
    category: 'checkout',
    message: 'Payment provider selected',
    metadata: ['provider' => $provider],
);
```

Для разбора полезнее breadcrumbs обычно оказываются теги и контекст: теги индексируются, по ним можно искать и
строить правила (`tags.tenant:…`). Имеет смысл проставлять то, по чему ошибки делят на «чьи»: тип клиента, очередь,
имя интеграции, а также `trace_id` — мост к [логам](../logging/loki/index.md) и [трейсам](../tracing/index.md).

## Sampling и квоты

Тарифицируется число принятых событий, поэтому один цикл с исключением на каждой итерации способен съесть месячную
квоту за ночь. Механизмы по порядку от SDK к серверу:

| Механизм | Где | Особенности |
|---|---|---|
| `ignore_exceptions` | SDK | список классов (с наследниками), которые не отправляются: 404, ошибки валидации |
| `before_send` | SDK | функция: вернуть `null` — событие отброшено |
| `sample_rate` | SDK | доля ошибок, по умолчанию `1.0`; статична, меняется только выкаткой |
| Inbound filters | сервер | фильтры по источнику, IP, релизу, тексту ошибки; применяются до rate limit |
| Rate limit на ключ (DSN) | сервер | потолок событий в минуту, час или день; сверх него — ответ 429 |
| Spike protection | сервер | отбрасывает события сверх порога, вычисленного от обычного объёма |
| Delete & Discard | сервер | удаляет issue и отбрасывает будущие события с её fingerprint |

Rate limit, Delete & Discard и фильтры по релизу и тексту ошибки доступны на тарифах Business и Enterprise.

Решения:

- `sample_rate` для ошибок лучше оставить `1.0`. Сэмплирование ошибок прячет редкие, то есть самые интересные.
  От наводнения защищает rate limit на ключ: он срабатывает только при всплеске.
- Шум режут на входе в SDK. Исключение, которое является штатным ответом приложения (404, 422, отказ в доступе),
  ошибкой для трекера не является.
- Отдельный DSN на окружение позволяет поставить staging жёсткий лимит и не трогать production.

## Performance и tracing

Sentry принимает и трейсы: transaction — один запрос или задача очереди, внутри неё spans (SQL, HTTP-вызовы,
рендер). Это включается отдельно от ошибок: пока не задан `traces_sample_rate` или `traces_sampler`, транзакции не
отправляются.

- `traces_sample_rate` — единая доля. `traces_sampler` — функция, которая решает по каждой транзакции; если заданы
  оба, действует `traces_sampler`.
- Решение о сэмплировании наследуется дочерними spans и нижележащими сервисами. Переопределять решение родителя не
  рекомендуется: трейс получится с дырами.
- В Laravel по умолчанию включены spans для SQL-запросов, представлений, исходящих HTTP-запросов и задач очереди;
  spans команд Redis и транзакции для несуществующих маршрутов выключены (`tracing.redis_commands`,
  `tracing.missing_routes`).
- Профилирование включается `profiles_sample_rate` и требует расширения Excimer; доля считается от уже
  сэмплированных транзакций.

Начинать стоит с малой доли и поднимать её, глядя на объём. Если в системе уже есть трассировка на
[OpenTelemetry](../tracing/opentelemetry/index.md), две параллельные системы трейсов обычно не нужны: общая точка —
`trace_id` в теге события.

## Очистка PII

По умолчанию (`send_default_pii: false`) SDK не отправляет персональные данные, которые собирают интеграции. Этого
недостаточно — данные попадают в события другими путями:

- значения локальных переменных и аргументов в stack trace;
- breadcrumbs: SQL-запросы, строки логов, query string исходящих запросов;
- тело и query string входящего запроса (`max_request_body_size` по умолчанию `medium` — до 10 000 байт);
- имена транзакций, если маршрут не параметризован и в URL остался идентификатор;
- сообщения исключений, в которые подставили e-mail или номер телефона.

Три уровня очистки: в SDK через `before_send` и `before_send_transaction` (данные не покидают инфраструктуру, но
правка требует выкатки); на сервере правилами scrubbing в настройках проекта (действуют сразу на новые события);
в Relay — прокси между SDK и Sentry. Надёжнее всего первый уровень, второй — страховка.

## Инициализация в Laravel

Руководство Sentry описывает установку для Laravel 11 и новее:

```bash
composer require sentry/sentry-laravel
php artisan sentry:publish --dsn=https://examplePublicKey@o0.ingest.sentry.io/0
php artisan sentry:test
```

Перехват необработанных исключений подключается в `bootstrap/app.php`:

```php
<?php

use Illuminate\Foundation\Application;
use Illuminate\Foundation\Configuration\Exceptions;
use Sentry\Laravel\Integration;

return Application::configure(basePath: dirname(__DIR__))
    ->withExceptions(function (Exceptions $exceptions): void {
        Integration::handles($exceptions);
    })
    ->create();
```

Фрагмент `config/sentry.php`:

```php
<?php

return [
    'dsn' => env('SENTRY_LARAVEL_DSN'),
    'release' => env('SENTRY_RELEASE'),
    'environment' => env('SENTRY_ENVIRONMENT'),
    'sample_rate' => 1.0,
    'traces_sampler' => [App\Support\SentryHooks::class, 'tracesSampler'],
    'send_default_pii' => false,
    'before_send' => [App\Support\SentryHooks::class, 'beforeSend'],
    'ignore_exceptions' => [
        Symfony\Component\HttpKernel\Exception\NotFoundHttpException::class,
        Illuminate\Validation\ValidationException::class,
    ],
    'breadcrumbs' => [
        'sql_queries' => true,
        'sql_bindings' => false,
    ],
];
```

Обработчики задаются парой «класс, метод», как в документации SDK:

```php
<?php

declare(strict_types=1);

namespace App\Support;

use Sentry\Event;
use Sentry\Tracing\SamplingContext;

final class SentryHooks
{
    public static function beforeSend(Event $event): ?Event
    {
        $request = $event->getRequest();
        unset($request['cookies'], $request['data']);
        $event->setRequest($request);

        return $event;
    }

    public static function tracesSampler(SamplingContext $context): float
    {
        if ($context->getParentSampled() !== null) {
            return $context->getParentSampled() ? 1.0 : 0.0;
        }

        $name = $context->getTransactionContext()?->getName() ?? '';

        if (str_contains($name, '/health')) {
            return 0.0;
        }

        return 0.05;
    }
}
```

`beforeSend` здесь убирает из события cookies и тело запроса. `tracesSampler` наследует решение родителя, не
трассирует health-check и берёт 5% остального. Значения в `.env`: `SENTRY_LARAVEL_DSN`, `SENTRY_RELEASE`,
`SENTRY_ENVIRONMENT`; release подставляет CI при сборке образа.

## Разбор потока ошибок

Статусы issue в Sentry:

- New — создана за последние 7 дней; затем автоматически становится Ongoing.
- Escalating — объём событий превысил прогноз; Regressed — закрытая issue вернулась в более новом релизе. Обе
  через 7 дней тоже переходят в Ongoing.
- Archived — скрыта, по умолчанию «пока не начнёт расти»; варианты — навсегда, на срок, до N событий или
  N затронутых пользователей.
- Resolved — закрыта: сразу, в текущем или в следующем релизе.

Процесс, который удерживает поток разбираемым:

1. У потока есть дежурный. Его задача — не чинить всё, а по каждой issue из New, Escalating и Regressed принять
   решение за день: в работу (заявка и исполнитель), в архив «до роста» либо исключить на уровне SDK как шум.
2. Критерий важности — число затронутых пользователей и место в продукте, а не число событий: тысяча событий от
   одного бота весят меньше десяти на оплате.
3. После каждого релиза — просмотр issue, впервые появившихся в нём. Это самый дешёвый момент для исправления:
   автор изменения ещё помнит контекст.
4. Исправленное закрывают как «Resolved in next release», чтобы возврат ошибки стал заметным событием Regressed.
5. Шум устраняют в источнике: `ignore_exceptions`, `before_send`, исправление группировки. Архивировать одну и ту же
   issue каждую неделю — признак, что правило не написано.
6. Уведомления в чат — только на новые и регрессировавшие issue в production. Уведомление на каждое событие
   обучает команду не читать канал.

Признак запущенного трекера: тысячи issue в Ongoing, никто не знает, какие из них настоящие. Лечится разовым
массовым архивированием «до роста» всего, что старше месяца, и включением процесса с этого момента.

## См. также

- [APM](../apm/index.md) — мониторинг производительности приложения.
- [Alertmanager](../alerting/alertmanager/index.md) — алерты на симптомы; error tracker их не заменяет.
- [Loki](../logging/loki/index.md) — логи вокруг ошибки по `trace_id`.
- [Post-Mortems](../../../operational-excellence/incident-management/post-mortems/index.md) — issue и её история как
  материал для разбора инцидента.

## Источники

- [Sentry: Laravel SDK](https://docs.sentry.io/platforms/php/guides/laravel/)
- [Sentry: Laravel — basic options](https://docs.sentry.io/platforms/php/guides/laravel/configuration/options/) и
  [Laravel options](https://docs.sentry.io/platforms/php/guides/laravel/configuration/laravel-options/)
- [Sentry: Laravel — sampling](https://docs.sentry.io/platforms/php/guides/laravel/configuration/sampling/)
- [Sentry: Issue grouping](https://docs.sentry.io/concepts/data-management/event-grouping/) и
  [Fingerprint rules](https://docs.sentry.io/concepts/data-management/event-grouping/fingerprint-rules/)
- [Sentry: Scrubbing sensitive data (Laravel)](https://docs.sentry.io/platforms/php/guides/laravel/data-management/sensitive-data/)
- [Sentry: Manage your event stream](https://docs.sentry.io/pricing/quotas/manage-event-stream-guide/)
- [Sentry: Issue states and triage](https://docs.sentry.io/product/issues/states-triage/)
- [Sentry: Releases setup](https://docs.sentry.io/product/releases/setup/)
