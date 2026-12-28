# Журнал событий безопасности и аудит действий

Обычный лог отвечает «почему упало». Здесь вопросы другие: «кто подбирает пароли», «кто изменил цену», «чьи данные
прочитали». В OWASP Top 10:2025 это A09 — Security Logging and Alerting Failures: без записи взлом не обнаружить, без
алерта запись никто не прочтёт.

Сверено с OWASP, документацией PostgreSQL 19, pgAudit и Kubernetes. Примеры выполнены на Laravel 13.49, PostgreSQL 17.11
и Loki 3.5 (декабрь 2026).

## Два разных журнала

| | События безопасности | Журнал действий (audit trail) |
|---|---|---|
| Вопрос | Нас атакуют? | Кто, что и когда изменил? |
| Примеры | Неудачный вход, отказ в правах, превышение лимита | Изменение цены, возврат денег, выдача роли |
| Читает | Дежурный, алерт | Поддержка, безопасность, разбор спора |
| Где | Поток логов: Loki, SIEM | Таблица в базе, копия вне её |
| Потеря записи | Неприятна | Недопустима |
| Связь с транзакцией | Пишется и при откате | Фиксируется вместе с изменением |

Их путают в обе стороны: спор о возврате пытаются разобрать по логам, удалённым через месяц, а подбор паролей складывают
в таблицу, которая растёт со скоростью атаки.

## Что записывать

| Группа | События |
|---|---|
| Вход | Успех, отказ, блокировка, смена и сброс пароля, второй фактор, выпуск и отзыв токена |
| Доступ | Отказ в правах, обращение к чужому объекту, смена ролей |
| Администрирование | Всё, что делает администратор, вход под чужим пользователем, аварийный доступ |
| Данные | Экспорт, массовое чтение, просмотр чувствительных полей, удаление |
| Деньги | Изменение цены, возврат, смена реквизитов |
| Система | Отказ проверки подписи вебхука, повтор одноразового токена, выключение самого журнала |

Успешный вход пишут обязательно: «двадцать отказов, затем успех» — главный признак взлома, и без последней строки его
нет.

### Поля

Когда, кто, что, над чем, откуда, результат, `request_id`. Имена событий — из закрытого списка: `authn.login.failed`, а
не «Пользователь не смог войти». По ним строят алерты, и переименование — такое же ломающее изменение, как в API.
Готовый словарь есть у OWASP.

### Чего в журнале быть не должно

Пароли (и неверные: в них опечатка от настоящего), токены, идентификаторы сессий, номера карт, тела запросов целиком.
Идентификатор сессии для связи событий заменяют на HMAC. IP — тоже персональные данные, у них есть срок хранения:
[персональные данные в коде](../compliance/personal-data-in-code/index.md).

## События входа в Laravel

Фреймворк уже отправляет `Login`, `Failed`, `Lockout`, `Logout`, `PasswordReset`. Нужен слушатель и отдельный канал.

```php
'security' => [
    'driver' => 'monolog',
    'level' => 'info',
    'handler' => StreamHandler::class,
    'handler_with' => ['stream' => 'php://stderr'],
    'formatter' => JsonFormatter::class,
],
```

```php
final class LogFailedLogin
{
    public function __construct(private Request $request) {}

    public function handle(Failed $event): void
    {
        $login = Str::lower((string) ($event->credentials['email'] ?? ''));

        Log::channel('security')->warning('authn.login.failed', [
            'user_id' => $event->user?->getAuthIdentifier(),
            'login_hash' => hash_hmac('sha256', $login, (string) config('app.log_hash_key')),
            'ip' => $this->request->ip(),
        ]);
    }
}
```

- `$event->credentials` содержит **введённый пароль открытым текстом**. Записать событие целиком — записать пароль.
- `user_id` пуст, если такого логина нет. `login_hash` позволяет видеть подбор и по несуществующим логинам, не сохраняя
  адрес.
- `ip()` за балансировщиком вернёт адрес балансировщика, пока не настроены
  [доверенные прокси](../../web-development/http/headers-and-cookies/index.md).
- `Context::add('request_id', …)` добавляет поле во все записи запроса.

Отказы в правах собирают в одном месте:

```php
Gate::after(function (User $user, string $ability, ?bool $result, array $arguments): void {
    if ($result !== true) {
        Log::channel('security')->warning('authz.denied', [
            'actor_id' => $user->getKey(),
            'ability' => $ability,
        ]);
    }
});
```

`Gate::after` сработает и на `@can` в шаблоне, где отказ — норма. В API без шаблонов это не мешает, иначе события пишут
из обработчика `AuthorizationException`. Чужая запись, не найденная через `findOrFail`, до Gate не доходит: частые 404
по маршрутам с идентификатором считают отдельно.

### Подделка записей

Драйверы `single` и `daily` в Laravel сохраняют переводы строк. Логин

```text
bob⏎[2026-12-28 10:00:00] production.INFO: login ok user=admin
```

даёт в файле две строки, и вторая неотличима от настоящей. То же происходит и со значением в контексте. `JsonFormatter`
экранирует перевод строки, и запись остаётся одной. Это и есть причина писать события безопасности в JSON, а данные
пользователя — в поля, а не в текст сообщения.

## Журнал действий

```sql
CREATE TABLE audit_log (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    occurred_at timestamptz NOT NULL DEFAULT now(),
    actor_type text NOT NULL,
    actor_id bigint,
    action text NOT NULL,
    object_type text NOT NULL,
    object_id bigint NOT NULL,
    changes jsonb NOT NULL DEFAULT '{}',
    reason text,
    request_id text
);

CREATE INDEX ON audit_log (object_type, object_id, occurred_at);
CREATE INDEX ON audit_log (actor_type, actor_id, occurred_at);

REVOKE ALL ON audit_log FROM shop_rw, shop_ro;
GRANT INSERT ON audit_log TO shop_rw;
```

`REVOKE` обязателен, если в базе настроены
[права по умолчанию](../../databases/relational/postgres/roles-and-privileges/index.md): они уже выдали группе
приложения `UPDATE` и `DELETE` на новую таблицу.

`actor_type` различает пользователя, администратора, задачу по расписанию и внешнюю систему. Если администратор работает
под чужой учётной записью, пишут обоих.

```php
DB::transaction(function () use ($offerId, $price, $actor): void {
    $offer = Offer::query()->lockForUpdate()->findOrFail($offerId);
    $before = $offer->price;
    $offer->update(['price' => $price]);

    DB::table('audit_log')->insert([
        'actor_type' => 'user',
        'actor_id' => $actor->id,
        'action' => 'offer.price_changed',
        'object_type' => 'offer',
        'object_id' => $offer->id,
        'changes' => json_encode(['price' => [$before, $price]], JSON_THROW_ON_ERROR),
        'request_id' => Context::get('request_id'),
    ]);
});
```

- Запись в той же транзакции: нет изменения без следа и следа без изменения. По этой же причине **отклонённую попытку**
  сюда не пишут — откат её сотрёт. Она идёт в события безопасности.
- `lockForUpdate` нужен, чтобы «было» оказалось правдой при одновременных изменениях.
- В `changes` — только разрешённые поля. Снимок модели целиком утащит в журнал персональные данные.

### Только на вставку

С одним `INSERT` приложение не исправит и не удалит запись, даже если его взломали. Побочный эффект:

| Вызов | Результат |
|---|---|
| `DB::table('audit_log')->insert()` | работает |
| `AuditLog::insert()` | работает |
| `AuditLog::create()`, `insertGetId()` | `permission denied`: Laravel добавляет `RETURNING "id"`, а для него нужен `SELECT` |

Если нужен именно `create()`, выдают `GRANT SELECT (id)`: остальные колонки останутся закрыты. Читает журнал отдельная
роль. Владелец таблицы и суперпользователь по-прежнему могут всё, поэтому приложение
[не должно быть владельцем](../../databases/relational/postgres/roles-and-privileges/index.md), а копия журнала —
лежать там, где у администраторов базы нет прав: например, в S3 с Object Lock.

### Чем писать

| Способ | Плюс | Чего не видит |
|---|---|---|
| Явный вызов в сценарии | Знает смысл и причину | То, где забыли вызвать |
| События модели Eloquent, готовый пакет | Мало кода | Массовый `update()` через построитель, `DB::table()`, сырой SQL |
| Триггер в базе | Ловит любой SQL, и ручной | Кто пользователь: его передают через `set_config` |
| pgAudit | Ловит и чтение | Значения до изменения и смысл операции |

Для денег и прав — явный вызов. Триггер добавляют на таблицы, которые правят руками. Историю самих событий предметной
области даёт [event sourcing](../../fundamentals/app-architecture/event-sourcing/index.md), но ради аудита его не
вводят.

## PostgreSQL

Встроенное журналирование:

| Параметр | Что даёт |
|---|---|
| `log_connections`, `log_disconnections` | Кто и откуда подключался; отказ входа пишется всегда |
| `log_statement = 'ddl'` | Изменения структуры и ролей |
| `log_line_prefix` с `%u@%d/%a/%h` | Роль, база, приложение, адрес |

При `log_statement = 'ddl'` команда `ALTER ROLE … PASSWORD 'secret'` записывается вместе с паролем. pgAudit в той же
ситуации пишет `<REDACTED>`.

### pgAudit: чтение чувствительных колонок

Журналировать все `SELECT` дорого. Объектный режим пишет только то, на что есть права у роли-аудитора:

```sql
CREATE EXTENSION pgaudit;
CREATE ROLE auditor NOLOGIN;
GRANT SELECT (phone), UPDATE ON customers TO auditor;

ALTER SYSTEM SET pgaudit.role = 'auditor';
ALTER SYSTEM SET pgaudit.log = 'role, ddl';
SELECT pg_reload_conf();
```

Библиотека подключается через `shared_preload_libraries` и требует перезапуска. Результат для роли `support`:

| Запрос | Записан |
|---|---|
| `SELECT id FROM customers` | нет |
| `SELECT phone FROM customers WHERE id = 7` | да |
| `UPDATE customers SET phone = …` | да, даже если транзакция откатилась |
| `SELECT * FROM orders` | нет |

Границы: запись не транзакционна и при сбое может потеряться; `TRUNCATE` объектный режим не видит; суперпользователя
надёжно не проверить. Если всё приложение ходит под одной ролью, pgAudit покажет `shop_app`, а не человека: он полезен
для прямого доступа людей.

## Kubernetes

API-сервер умеет записывать, кто и что делал через API. Без `--audit-policy-file` не пишется ничего. В управляемом
кластере это настройка провайдера.

```yaml
apiVersion: audit.k8s.io/v1
kind: Policy
omitStages:
  - RequestReceived
rules:
  - level: Metadata
    resources:
      - group: ""
        resources: ["secrets", "configmaps", "serviceaccounts/token", "pods/exec"]
  - level: RequestResponse
    verbs: ["create", "update", "patch", "delete"]
    resources:
      - group: rbac.authorization.k8s.io
  - level: None
    verbs: ["get", "list", "watch"]
  - level: Metadata
```

Действует первое подошедшее правило. Для `secrets` — только `Metadata`: на уровне `Request` и выше значения секретов
попадут в журнал. Политика составлена по документации и в кластере не проверялась. Права — в
[Kubernetes RBAC](../access-control/kubernetes-rbac/index.md).

## Алерты

Запись без алерта прочтут после инцидента. Начинают с немногих правил:

| Сигнал | Условие |
|---|---|
| Перебор с одного адреса | Больше 20 разных логинов с одного IP за 5 минут |
| Подбор к одному аккаунту | Больше 10 отказов на логин за 15 минут |
| Перебор чужих объектов | Больше 20 отказов в правах у одного пользователя за 10 минут |
| Журнал замолчал | Нет ни одного события входа за час |
| Аварийный доступ, новая роль администратора | Любое событие |

```logql
count by (context_ip) (
  sum by (context_ip, context_login_hash) (
    count_over_time({app="api"} |= "authn.login.failed" | json | message="authn.login.failed" [5m])
  )
) > 20
```

```logql
sum by (context_login_hash) (
  count_over_time({app="api"} |= "authn.login.failed" | json | message="authn.login.failed" [15m])
) > 10
```

```logql
absent_over_time({app="api"} |= "authn.login" [1h])
```

Пороги — отправная точка, их подбирают по своему трафику: за одним адресом мобильного оператора сидят тысячи людей. IP и
`login_hash` остаются полями строки, а не [labels](../../infrastructure/observability/logging/loki/index.md).

У каждого правила есть [действие](../../operational-excellence/incident-management/runbooks/index.md): заблокировать,
включить капчу, отозвать сессии. Автоматическая блокировка аккаунта по числу отказов даёт атакующему способ
заблокировать кого угодно.

## Хранение

- События уходят с узла сразу: на взломанном сервере локальный файл сотрут.
- Поток безопасности отделён от отладочного: свой срок хранения, свой список читателей.
- Срок выбирают по тому, за сколько обнаруживают взлом, и по закону. PCI DSS требует 12 месяцев, из них три — в быстром
  доступе.
- Чтение журнала тоже записывается.
- `audit_log` секционируют по месяцам: старое удаляют `DROP TABLE` секции, а не `DELETE`.
- Часы синхронизированы, время — в UTC: иначе цепочку событий между сервисами не восстановить.
- Сбой канала событий не должен останавливать вход. Сбой записи в `audit_log`, наоборот, откатывает операцию.

## Проверка

1. Тест: неверный пароль создаёт событие, и в нём нет ни пароля, ни адреса почты.
2. Тест: изменение цены создаёт строку в `audit_log`, исключение после изменения — не создаёт.
3. Тест: `UPDATE` и `DELETE` по `audit_log` под ролью приложения падают.
4. Раз в квартал — учебный вопрос: «кто менял цену предложения 42 в прошлый вторник?» Засечь время до ответа.
5. На пентесте смотрят, сработали ли алерты.

## См. также

- [Аутентификация](../application-security/authentication/index.md) и
  [авторизация](../application-security/authorization/index.md) — откуда берутся события.
- [Logging](../../infrastructure/observability/logging/index.md) — общие правила логов.
- [Загрузка файлов](../application-security/file-uploads/index.md) — аудит импорта.

## Источники

- [OWASP Top 10:2025 — A09 Security Logging and Alerting Failures](https://owasp.org/Top10/2025/A09_2025-Security_Logging_and_Alerting_Failures/)
- [OWASP: Logging Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Logging_Cheat_Sheet.html)
- [OWASP: Logging Vocabulary Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Logging_Vocabulary_Cheat_Sheet.html)
- [Laravel: Authentication, Events](https://laravel.com/docs/13.x/authentication#events)
- [pgAudit](https://github.com/pgaudit/pgaudit)
- [PostgreSQL: Error Reporting and Logging](https://www.postgresql.org/docs/current/runtime-config-logging.html)
- [Kubernetes: Auditing](https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/)
