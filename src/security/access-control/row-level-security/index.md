# Row-Level Security в PostgreSQL

RLS добавляет условие ко всем запросам к таблице на уровне базы. Забытый `WHERE seller_id = …` в коде вернёт пустой
результат, а не чужие данные. Это второй слой:
[проверки в приложении](../../application-security/authorization/index.md) он не отменяет.

Примеры выполнены на PostgreSQL 17 и Laravel 13.49 (декабрь 2026).

## Настройка

```sql
CREATE ROLE app LOGIN;
GRANT SELECT, INSERT, UPDATE, DELETE ON offers TO app;

ALTER TABLE offers ENABLE ROW LEVEL SECURITY;
ALTER TABLE offers FORCE ROW LEVEL SECURITY;

CREATE POLICY seller_isolation ON offers
    USING (seller_id = NULLIF(current_setting('app.seller_id', true), '')::bigint)
    WITH CHECK (seller_id = NULLIF(current_setting('app.seller_id', true), '')::bigint);
```

- `USING` — какие строки видны и доступны для изменения. `WITH CHECK` — какие можно записать.
- `current_setting(…, true)` возвращает `NULL`, если параметр не задан. Сравнение с `NULL` не истинно — строк нет.
- `NULLIF(…, '')` нужен обязательно. После транзакции, где параметр ставили через `set_config(…, true)`, он
  становится **пустой строкой**, а не `NULL`, и приведение `''::bigint` упало бы с ошибкой.

## Кто обходит политики

Одна таблица на 10 000 строк, по 5000 у двух продавцов:

| Роль | Видит строк |
|---|---|
| Суперпользователь | 10 000 |
| Владелец таблицы | 10 000 |
| Владелец таблицы после `FORCE` | 0 |
| `app` без параметра | 0 |
| `app` с `app.seller_id = 1` | 5000 |

Политики не действуют на суперпользователя, роли с `BYPASSRLS` и, без `FORCE`, на владельца. Типичная ошибка:
приложение подключается той же ролью, которой выполняет миграции, — RLS включена и не работает. Нужны две роли:
владелец для миграций и `app` для запросов. Полная схема — в
[ролях и правах PostgreSQL](../../../databases/relational/postgres/roles-and-privileges/index.md).

## Поведение

- `UPDATE` чужой строки не падает, а возвращает `UPDATE 0`. Приложение обязано смотреть на число строк.
- `INSERT` с чужим `seller_id` — ошибка `new row violates row-level security policy`, SQLSTATE `42501`.
- Проверки внешних ключей и уникальности идут в обход политик: по ошибке уникальности можно узнать, что значение
  существует у другого.
- Представление выполняется с правами своего владельца. Чтобы действовали права вызывающего, нужен
  `security_invoker = true` (PostgreSQL 15+).
- Несколько разрешающих политик объединяются через `OR`: добавленная «ещё одна» расширяет доступ. Для
  дополнительного ограничения — `AS RESTRICTIVE`.

## Контекст в Laravel

```php
final class SetSellerContext
{
    public function handle(Request $request, Closure $next): Response
    {
        return DB::transaction(function () use ($request, $next): Response {
            DB::statement("SELECT set_config('app.seller_id', ?, true)", [(string) $request->user()->seller_id]);

            return $next($request);
        });
    }
}
```

Третий аргумент `true` ограничивает значение транзакцией. Это главное: при `SET` на уровне сессии соединение
вернётся в пул с чужим продавцом. PgBouncer в режиме транзакций, Octane и воркеры очередей используют одно
соединение для разных пользователей.

Цена такого middleware:

- весь запрос идёт в одной транзакции; внешние HTTP-вызовы внутри держат соединение и снимок;
- Laravel превращает исключение в ответ раньше, чем оно дойдёт до middleware. Транзакция тогда **фиксируется**,
  а не откатывается, поэтому запись по-прежнему оборачивают в свою транзакцию;
- `afterCommit`-задачи уйдут после завершения запроса.

Если это неприемлемо, контекст ставят в начале каждой транзакции use case.

## Производительность

Условие политики видно в плане как обычный фильтр:

```text
Index Scan using offers_pkey on offers
  Index Cond: (id = 2)
  Filter: (seller_id = (NULLIF(current_setting('app.seller_id'::text, true), ''::text))::bigint)
```

- Индексы под частые запросы начинают с `seller_id`.
- Подзапрос в политике может выполняться на каждую строку — таких избегают.
- Функции без `LEAKPROOF` в `WHERE` нельзя выполнить раньше политики, поэтому план иногда хуже ожидаемого.

## Когда брать

- **Подходит:** общая схема на много продавцов, сырой SQL и отчёты, прямой доступ аналитиков.
- **Не подходит:** правила зависят от состояния вне базы; запросы в основном от имени системы; команда не готова
  развести роли.

Служебные процессы, которым нужны все строки, получают отдельную роль с `BYPASSRLS`, а не отключение политики.
`pg_dump` под ролью без обхода завершится ошибкой, поэтому роль бэкапа проверяют отдельно.

## См. также

- [Connection pooling](../../../databases/performance/connection-pooling/index.md).
- [Least Privilege](../least-privilege/index.md).

## Источники

- [PostgreSQL: Row Security Policies](https://www.postgresql.org/docs/current/ddl-rowsecurity.html)
- [PostgreSQL: CREATE POLICY](https://www.postgresql.org/docs/current/sql-createpolicy.html)
