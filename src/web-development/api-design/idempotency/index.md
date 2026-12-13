# Idempotency Keys

Ключ идемпотентности позволяет безопасно повторять небезопасные запросы (POST, PATCH). Клиент присылает уникальный
ключ в заголовке `Idempotency-Key`, сервер запоминает результат первой обработки и на повтор с тем же ключом отдаёт
тот же ответ, не выполняя операцию второй раз. Страница — про ключи в HTTP API: область действия ключа, таблица в
PostgreSQL, состояния и гонки, middleware Laravel и главный трудный случай — побочный эффект во внешней системе.
Дедупликация сообщений из шины — в
[idempotent consumer](../../../distributed-systems/distributed-transactions/idempotent-consumer/index.md), общее
понятие — в [async-processing](../../../infrastructure/async-processing/patterns/idempotency/index.md).

Сверено с draft-ietf-httpapi-idempotency-key-header-09, RFC 9110, документацией Stripe API, PostgreSQL 19 и
исходниками Laravel 13 (декабрь 2026). Код на странице не запускался.

## Зачем

Клиент отправил `POST /payments`, соединение оборвалось по таймауту. Он не знает, дошёл ли запрос: оплата могла
пройти, а ответ потеряться. Повтор без защиты — двойное списание, отказ от повтора — потерянный платёж.

По RFC 9110 идемпотентны безопасные методы (GET, HEAD, OPTIONS, TRACE), PUT и DELETE: повтор даёт тот же результат на
сервере. POST и PATCH таковыми не являются, ключи нужны для них. Альтернатива ключу — сделать операцию идемпотентной по
устройству: клиент сам генерирует идентификатор ресурса и создаёт его через `PUT /orders/{uuid}`, повтор упирается в
уникальный ключ. Это работает для создания, но не для действий вроде «списать», «отправить», «перевести».

## Черновик IETF

Заголовок стандартизирует черновик draft-ietf-httpapi-idempotency-key-header рабочей группы httpapi. Последняя
версия — -09 от 21 ноября 2026 года, статус «WG Document»: RFC пока нет, в IESG документ не передан.

| Ситуация | Что предписывает черновик |
| --- | --- |
| Формат | Structured Field типа String: `Idempotency-Key: "8e03978e-40d5-43e8-bc93-6894a57f9324"` |
| Генерация | Рекомендован UUID (RFC 9562) или другой случайный идентификатор |
| Ключа нет, а эндпоинт его требует | `400` со ссылкой на документацию, пример — в формате Problem Details |
| Тот же ключ с другим телом | `422`, исходный результат не возвращается |
| Первый запрос с этим ключом ещё выполняется | `409`, клиент повторяет без изменений |
| Повтор после завершения | Ответ, согласованный с первым |
| Срок жизни ключей | Определяет сервер и публикует в документации; заголовка для него нет |

Черновик требует кавычек вокруг значения, а в примерах Stripe значение передаётся без кавычек. Поэтому сервер
снимает кавычки, если они есть, и принимает обе формы. Коды ошибок совпадают с таблицей в
[ошибках и валидации](../errors/index.md).

В разделе о безопасности черновик называет две угрозы: ключ без проверки формата попадает в запрос к хранилищу
(инъекция), а ключ с низкой энтропией можно угадать и получить чужой сохранённый ответ. Защита — фиксированный
формат с проверкой и составной ключ хранения, включающий аутентифицированного клиента.

## Область действия ключа

Ключ клиента сам по себе не уникален глобально, и хранить его надо в паре с тем, кто и куда его прислал:

| Составляющая | Зачем |
| --- | --- |
| Пользователь или тенант | Чужой ключ не даёт доступ к чужому ответу; совпадение UUID у двух клиентов не страшно |
| Метод и шаблон маршрута (`POST api/v1/payments`) | Один ключ на двух эндпоинтах — две разные операции |
| Значение ключа | Сам идентификатор попытки |
| Хеш тела запроса | Не входит в уникальность, хранится для проверки: тот же ключ с другим телом — `422` |

Хеш считают от сырого тела или от проверенных и нормализованных входных данных. Сырое тело проще, но клиент,
который при повторе пересобирает JSON с другим порядком полей, получит `422`. Нормализованные данные устойчивее, но
хеш тогда считается после валидации. В хеш включают параметры строки запроса, если они влияют на операцию.

## Таблица ключей в PostgreSQL

```sql
CREATE TABLE idempotency_keys (
    id               bigint      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id          bigint      NOT NULL,
    endpoint         text        NOT NULL,
    idempotency_key  text        NOT NULL,
    request_hash     text        NOT NULL,
    status           text        NOT NULL CHECK (status IN ('processing', 'completed', 'failed')),
    recovery_point   text,
    lock_token       uuid,
    locked_until     timestamptz,
    response_status  smallint,
    response_headers jsonb,
    response_body    text,
    created_at       timestamptz NOT NULL DEFAULT now(),
    completed_at     timestamptz,
    UNIQUE (user_id, endpoint, idempotency_key)
);

CREATE INDEX idempotency_keys_created_at_idx ON idempotency_keys (created_at);
```

- `lock_token` и `locked_until` — аренда: кто сейчас выполняет запрос и до какого момента.
- `recovery_point` — последний завершённый шаг операции с внешними вызовами (см. ниже).
- Ответ хранится целиком: код, нужные заголовки (`Content-Type`, `Location`) и тело.

## Состояния и ответ на повтор

| Что нашли по ключу | Что это значит | Ответ |
| --- | --- | --- |
| Ничего | Первый запрос | Захватить ключ и выполнить |
| Хеш тела не совпал | Ключ переиспользован для другой операции | `422` |
| `processing`, аренда не истекла | Первый запрос ещё выполняется | `409` и `Retry-After` |
| `processing`, аренда истекла | Первый исполнитель умер, его транзакция откатилась | Захватить заново и выполнить |
| `completed` | Результат сохранён | Сохранённый ответ и `Idempotent-Replayed: true` |
| `failed` | Операция остановилась после внешнего вызова | Продолжить с `recovery_point` или вернуть ошибку |

Что сохранять как результат:

- Успех (2xx) и бизнес-отказ (`409 offer-out-of-stock`) — сохраняются: повтор должен получить тот же исход.
- Отказ до выполнения (`400`, `401`, `403`, `422` валидации, `429`) — не сохраняется, ключ освобождается. Клиент
  исправляет запрос и повторяет. Stripe поступает так же: результат фиксируется, только когда выполнение эндпоинта
  началось.
- `5xx` после отката всей транзакции — ключ освобождается, повтор выполнит операцию заново. Если же до сбоя был
  внешний вызов, освобождать ключ нельзя: это случай `failed`.

`Idempotent-Replayed` — не стандартный заголовок, а соглашение этого API: в логах видно, что ответ повторный.

## Гонка двух запросов с одним ключом

Клиент с агрессивным ретраем присылает второй запрос, пока первый ещё работает. Проверка «`SELECT`, потом
`INSERT`» не защищает: оба запроса увидят пустоту. Защищает уникальный индекс:

```sql
INSERT INTO idempotency_keys (user_id, endpoint, idempotency_key, request_hash, status, lock_token, locked_until)
VALUES (42, 'POST api/v1/payments', '8e03978e-40d5-43e8-bc93-6894a57f9324', 'b5bb9d80...', 'processing',
        '0f8a3c1e-5d2b-4e7a-9c61-2b7d4e8f1a90', now() + interval '2 minutes')
ON CONFLICT DO NOTHING;
```

Одна вставленная строка — ключ наш; ноль — ключ уже есть, его читают и действуют по таблице состояний. Если
конкурирующая вставка ещё не закоммичена, второй `INSERT` ждёт её завершения, поэтому захват делают отдельной
короткой транзакцией.

В PostgreSQL 19 появился `ON CONFLICT DO SELECT`: атомарно «вставить или вернуть существующую строку», при
необходимости с блокировкой. Захват и чтение укладываются в один запрос; свой ли ключ, видно по `lock_token`:

```sql
INSERT INTO idempotency_keys AS k (user_id, endpoint, idempotency_key, request_hash, status, lock_token, locked_until)
VALUES (42, 'POST api/v1/payments', '8e03978e-40d5-43e8-bc93-6894a57f9324', 'b5bb9d80...', 'processing',
        '0f8a3c1e-5d2b-4e7a-9c61-2b7d4e8f1a90', now() + interval '2 minutes')
ON CONFLICT (user_id, endpoint, idempotency_key) DO SELECT FOR UPDATE
RETURNING k.*;
```

Захват после истёкшей аренды — условный `UPDATE ... SET lock_token = :new WHERE status = 'processing' AND
locked_until < now()`: из двух претендентов строку получит один. Аренда должна быть длиннее самого долгого
запроса (`max_execution_time`, таймауты ingress и nginx —
[таймауты](../../../infrastructure/resilience/timeout-strategies/index.md)), иначе ключ захватят у живого
исполнителя. Запись результата проверяет `lock_token`: исполнитель, у которого ключ уже забрали, откатывается.

Другой вариант — вставлять ключ в ту же транзакцию, что и бизнес-изменения. Тогда конкурирующий запрос сам ждёт на
уникальном индексе до коммита первого, аренда не нужна. Цена — соединение с базой и воркер второго запроса
заняты всё это время; годится для коротких операций без внешних вызовов.

## Middleware Laravel

В ядре Laravel 13 готового middleware для ключей идемпотентности нет; сторонние пакеты есть, у них стоит проверить,
где хранится состояние (кэш или база) и как обрабатывается гонка. Ниже — вариант для операций, весь эффект которых
лежит в той же базе: бизнес-изменения и сохранённый ответ коммитятся одной транзакцией.

```php
<?php

declare(strict_types=1);

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;
use Symfony\Component\HttpFoundation\Response;

final class EnsureIdempotency
{
    private const TABLE = 'idempotency_keys';
    private const LEASE_SECONDS = 120;
    private const NOT_EXECUTED = [400, 401, 403, 404, 422, 429];

    public function handle(Request $request, Closure $next): Response
    {
        $key = trim((string) $request->header('Idempotency-Key', ''), '"');

        if (! Str::isUuid($key)) {
            return $this->problem(400, 'idempotency-key-required', 'Нужен заголовок Idempotency-Key с UUID');
        }

        $scope = [
            'user_id' => $request->user()->getAuthIdentifier(),
            'endpoint' => $request->method().' '.$request->route()->uri(),
            'idempotency_key' => $key,
        ];
        $hash = hash('sha256', $request->getContent());
        $token = (string) Str::uuid();

        if (! $this->claim($scope, $hash, $token)) {
            return $this->replay($scope, $hash);
        }

        DB::beginTransaction();
        $response = $next($request);
        $status = $response->getStatusCode();

        if ($status >= 500 || in_array($status, self::NOT_EXECUTED, true)) {
            DB::rollBack();
            DB::table(self::TABLE)->where($scope)->where('lock_token', $token)->delete();

            return $response;
        }

        $saved = DB::table(self::TABLE)->where($scope)->where('lock_token', $token)->update([
            'status' => 'completed',
            'response_status' => $status,
            'response_headers' => json_encode(array_filter([
                'Content-Type' => $response->headers->get('Content-Type'),
                'Location' => $response->headers->get('Location'),
            ])),
            'response_body' => $response->getContent(),
            'completed_at' => now(),
        ]);

        if ($saved === 0) {
            DB::rollBack();

            return $this->problem(409, 'idempotency-key-in-progress', 'Запрос с этим ключом уже выполняется');
        }

        DB::commit();

        return $response;
    }

    private function claim(array $scope, string $hash, string $token): bool
    {
        $lease = now()->addSeconds(self::LEASE_SECONDS);

        $inserted = DB::table(self::TABLE)->insertOrIgnore($scope + [
            'request_hash' => $hash,
            'status' => 'processing',
            'lock_token' => $token,
            'locked_until' => $lease,
        ]);

        if ($inserted === 1) {
            return true;
        }

        return DB::table(self::TABLE)
            ->where($scope)
            ->where('request_hash', $hash)
            ->where('status', 'processing')
            ->where('locked_until', '<', now())
            ->update(['lock_token' => $token, 'locked_until' => $lease]) === 1;
    }

    private function replay(array $scope, string $hash): Response
    {
        $row = DB::table(self::TABLE)->where($scope)->first();

        if ($row !== null && ! hash_equals($row->request_hash, $hash)) {
            return $this->problem(422, 'idempotency-key-reused', 'Ключ уже использован с другим телом запроса');
        }

        if ($row === null || $row->status !== 'completed') {
            return $this->problem(409, 'idempotency-key-in-progress', 'Запрос с этим ключом уже выполняется', [
                'Retry-After' => '1',
            ]);
        }

        $headers = json_decode($row->response_headers, true) + ['Idempotent-Replayed' => 'true'];

        return new Response($row->response_body, $row->response_status, $headers);
    }

    private function problem(int $status, string $slug, string $title, array $headers = []): JsonResponse
    {
        return new JsonResponse(
            ['type' => 'https://api.example.kz/problems/'.$slug, 'title' => $title, 'status' => $status],
            $status,
            ['Content-Type' => 'application/problem+json'] + $headers,
        );
    }
}
```

Пояснения:

- Middleware маршрута получает уже отрисованный ответ даже при исключении в контроллере: конвейер маршрутизации
  ловит исключение и рендерит его через обработчик. Поэтому решение принимается по коду ответа, а откат делается
  вручную.
- `insertOrIgnore` на PostgreSQL компилируется в `INSERT ... ON CONFLICT DO NOTHING` и возвращает число вставленных
  строк. Захват идёт в автокоммите, до `beginTransaction`, и сразу виден конкурентам.
- Задачи очереди, поставленные во время запроса, отправляют с `afterCommit`, иначе откат оставит их в очереди.
- Строка в состоянии `processing` с истёкшей арендой здесь означает, что бизнес-транзакция не закоммитилась:
  ответ и изменения фиксируются вместе. Поэтому повторное выполнение безопасно.

## Побочный эффект во внешней системе

Списание у платёжного провайдера, письмо, SMS не входят в транзакцию PostgreSQL. Между «провайдер списал» и
«записали результат» процесс может упасть, и middleware выше уже не спасает: откат базы не отменит списание.

Приём — разбить операцию на атомарные фазы (термин из статьи Brandur о ключах в стиле Stripe). Каждая фаза — локальная
транзакция, которая заканчивается записью `recovery_point`; внешние вызовы стоят между фазами:

1. Первая фаза: захват ключа, запись `payments` в статусе `pending` с собственным ключом для провайдера
   (`provider_key`, производный от идентификатора платежа). Коммит, `recovery_point = 'payment_created'`.
2. Внешний вызов: списание с `Idempotency-Key: <provider_key>`.
3. Вторая фаза: сохранить ответ провайдера, статус платежа, ответ клиенту; `recovery_point = 'charge_created'`,
   статус ключа `completed`.

```php
$result = Http::withHeaders(['Idempotency-Key' => $payment->provider_key])
    ->timeout(10)
    ->post($providerUrl.'/charges', ['amount' => $payment->amount, 'reference' => $payment->id]);
```

Повтор клиента с тем же ключом находит `recovery_point = 'payment_created'` и повторяет шаг 2 с тем же
`provider_key`; провайдер распознаёт повтор и второй раз не списывает. Ошибка карты — исход окончательный, её
сохраняют как ответ (`402` или `409`) со статусом `completed`. Недоступность провайдера — `503`, ключ остаётся на
точке восстановления, клиент повторяет.

Если провайдер не поддерживает ключи идемпотентности, перед повтором шага 2 запрашивают статус операции по своему
`reference`: нашлась — берут её результат, не нашлась — списывают. Когда и этого нет, ключ переводят в `failed` и
отдают ошибку, требующую ручной сверки, а не повторяют вслепую.

Асинхронный вариант часто проще: запрос в одной транзакции создаёт платёж и событие в
[outbox](../../../distributed-systems/distributed-transactions/outbox/index.md), сохраняет ответ `202 Accepted` с
`Location: /payments/{id}` и завершает ключ. Списание выполняет воркер как
[идемпотентный потребитель](../../../distributed-systems/distributed-transactions/idempotent-consumer/index.md),
передавая провайдеру тот же ключ; клиент узнаёт исход через `GET` или вебхук. HTTP-ключ при этом защищает только
создание задания, а не само списание.

Письмо получатель не дедуплицирует: выбирают, что хуже — потеря или дубль, и ставят отметку до или после отправки.

## Срок хранения ключей

- Срок должен перекрывать окно повторов клиента, включая ручной повтор после разбора ошибки. Stripe удаляет ключи
  не раньше чем через 24 часа; Brandur предлагает около 72 часов, чтобы ошибку, выкаченную в пятницу, успели
  исправить и повторить в понедельник.
- После удаления повтор с тем же ключом выполняется как новый запрос. Это поведение и сам срок записывают в
  документацию API, как требует черновик.
- Очистка — пачками по индексу `created_at` или секциями по дням. Тела ответов делают таблицу тяжёлой.
- Redis с `SET NX EX` годится как дешёвая блокировка, но не как хранилище результата: запись в Redis и коммит в
  PostgreSQL не атомарны, между ними снова окно сбоя.

## Что делает клиент

- Генерирует ключ один раз на бизнес-операцию (нажатие «Оплатить»), до первой попытки, и хранит его до получения
  окончательного ответа — мобильное приложение переживает с ним перезапуск.
- Повторяет с тем же ключом при обрыве сети, таймауте, `5xx`, `409` «в процессе» — с backoff
  ([retry](../../../infrastructure/resilience/retry-patterns/index.md)).
- Не повторяет при `422` и других `4xx`: нужно исправить запрос, а для изменённого запроса — взять новый ключ.

## Типичные ошибки

- Ключ уникален глобально, без пользователя и эндпоинта: чужой клиент с тем же UUID получает чужой ответ.
- Проверка через `SELECT` перед `INSERT` без уникального индекса — гонка пропускает оба запроса.
- Ключ захватывается внутри длинной транзакции с внешним вызовом: соединения с базой висят, конкуренты ждут.
- Ключ освобождается после `5xx`, хотя внешнее списание уже прошло, — повтор списывает второй раз.
- Ответ сохраняется после коммита бизнес-транзакции отдельной записью: сбой между ними оставляет ключ в
  `processing`, а повтор выполняет операцию заново.

## См. также

- [Ошибки и валидация](../errors/index.md) — коды `409`, `422`, типы проблем для ключей.
- [Problem Details](../problem-details/index.md) — формат тел ошибок.
- [Методы и коды состояния](../../http/methods-and-status-codes/index.md) — safe и idempotent методы.
- [Idempotent Consumer](../../../distributed-systems/distributed-transactions/idempotent-consumer/index.md),
  [Transactional Outbox](../../../distributed-systems/distributed-transactions/outbox/index.md),
  [Saga](../../../distributed-systems/distributed-transactions/saga-pattern/index.md)
- [Idempotency в асинхронной обработке](../../../infrastructure/async-processing/patterns/idempotency/index.md)
- [Retry Patterns](../../../infrastructure/resilience/retry-patterns/index.md),
  [Timeout Strategies](../../../infrastructure/resilience/timeout-strategies/index.md)
- [Webhooks](../../webhooks/index.md) — та же задача на стороне получателя.

## Источники

- [draft-ietf-httpapi-idempotency-key-header-09](https://datatracker.ietf.org/doc/draft-ietf-httpapi-idempotency-key-header/09/)
- [RFC 9110: HTTP Semantics, Idempotent Methods](https://www.rfc-editor.org/rfc/rfc9110#name-idempotent-methods)
- [Stripe API: Idempotent requests](https://docs.stripe.com/api/idempotent_requests)
- [Brandur Leach: Implementing Stripe-like Idempotency Keys in Postgres](https://brandur.org/idempotency-keys)
- [PostgreSQL 19: INSERT, ON CONFLICT](https://www.postgresql.org/docs/current/sql-insert.html#SQL-ON-CONFLICT)
- [laravel/framework 13.x: Query Builder](https://github.com/laravel/framework/blob/13.x/src/Illuminate/Database/Query/Builder.php)
- [laravel/framework 13.x: Routing Pipeline](https://github.com/laravel/framework/blob/13.x/src/Illuminate/Routing/Pipeline.php)
- [Laravel 13.x: Middleware](https://laravel.com/docs/13.x/middleware)
