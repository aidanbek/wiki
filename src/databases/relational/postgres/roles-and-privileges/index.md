# Роли и права в PostgreSQL

Частая схема «приложение ходит владельцем базы» означает, что SQL-инъекция может удалить таблицу, а ошибка в консоли —
изменить боевые данные. Разделение ролей стоит десяти строк SQL и ограничивает ущерб.

Сверено с документацией PostgreSQL 19, примеры выполнены на 17.11 (декабрь 2026).

## Модель

- Роль — и пользователь, и группа. Пользователь — роль с `LOGIN`. Роли общие для всего кластера, а не для одной базы.
- У каждого объекта есть владелец. Менять структуру и удалять объект может только он (и суперпользователь): отдельного
  права на `ALTER TABLE` нет.
- Чтобы прочитать таблицу, нужны три права: `CONNECT` на базу, `USAGE` на схему, `SELECT` на таблицу.
- `PUBLIC` — все роли сразу. По умолчанию ему доступны `CONNECT` и `TEMPORARY` на базу и `EXECUTE` на функции.
- С версии 15 обычная роль не может создавать таблицы в схеме `public`. База, обновлённая со старой версии, сохраняет
  прежние права: там нужен `REVOKE CREATE ON SCHEMA public FROM PUBLIC`.

## Схема ролей для сервиса

| Роль | Вход | Кто использует | Права |
|---|---|---|---|
| `shop_owner` | нет | никто напрямую | владеет базой, схемой и таблицами |
| `shop_migrator` | да | джоб миграций | член `shop_owner` |
| `shop_rw` | нет | группа | `SELECT`, `INSERT`, `UPDATE`, `DELETE` |
| `shop_app` | да | приложение и воркеры | член `shop_rw` |
| `shop_ro` | нет | группа | `SELECT` |
| `analyst` | да | человек или BI | член `shop_ro` |

Права выдают группам, а вход — отдельным ролям. Тогда замена пароля или уход человека не затрагивает права на таблицы.

```sql
CREATE ROLE shop_owner NOLOGIN;
CREATE ROLE shop_rw NOLOGIN;
CREATE ROLE shop_ro NOLOGIN;
CREATE ROLE shop_migrator LOGIN IN ROLE shop_owner;
CREATE ROLE shop_app LOGIN CONNECTION LIMIT 50 IN ROLE shop_rw;
CREATE ROLE analyst LOGIN IN ROLE shop_ro;

CREATE DATABASE shop OWNER shop_owner;
REVOKE CONNECT, TEMPORARY ON DATABASE shop FROM PUBLIC;
GRANT CONNECT ON DATABASE shop TO shop_owner, shop_rw, shop_ro;

ALTER ROLE shop_migrator IN DATABASE shop SET role TO 'shop_owner';
ALTER ROLE shop_app IN DATABASE shop SET statement_timeout = '5s';
```

Дальше — внутри базы `shop`:

```sql
CREATE SCHEMA shop AUTHORIZATION shop_owner;
GRANT USAGE ON SCHEMA shop TO shop_rw, shop_ro;

ALTER DEFAULT PRIVILEGES FOR ROLE shop_owner IN SCHEMA shop
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO shop_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE shop_owner IN SCHEMA shop
    GRANT USAGE ON SEQUENCES TO shop_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE shop_owner IN SCHEMA shop
    GRANT SELECT ON TABLES TO shop_ro;
```

`SET role` у мигратора — ключевая строка. Без неё таблицы из миграций принадлежали бы `shop_migrator`, и права по
умолчанию, заданные для `shop_owner`, на них бы не подействовали.

Что получилось:

| Действие | `shop_app` | `analyst` |
|---|---|---|
| `INSERT … RETURNING id` в новую таблицу из миграции | да | нет |
| `SELECT` | да | да |
| `TRUNCATE` | `permission denied` | `permission denied` |
| `ALTER TABLE` | `must be owner of table` | `must be owner of table` |
| `CREATE TABLE public.t` | `permission denied for schema public` | то же |
| `CREATE TEMP TABLE` | `permission denied` | то же |

Если код использует временные таблицы, `TEMPORARY` возвращают явно.

В Laravel это два соединения в `config/database.php` и `php artisan migrate --database=pgsql_migrations`. Пароль
мигратора получает только джоб миграций, а не поды приложения.

## Права по умолчанию

`ALTER DEFAULT PRIVILEGES` — главный источник «вчера работало, сегодня `permission denied`»:

- действует только на **будущие** объекты; на существующие нужен `GRANT … ON ALL TABLES IN SCHEMA`;
- действует только на объекты, созданные ролью из `FOR ROLE`. Таблица, которую администратор создал вручную под
  `postgres`, приложению недоступна;
- без `FOR ROLE` настройка относится к текущей роли;
- смена владельца права по умолчанию не применяет: после `ALTER TABLE … OWNER TO` нужен ещё и `GRANT`.

Найти таблицы с чужим владельцем:

```sql
SELECT n.nspname, c.relname, c.relowner::regrole
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE c.relkind IN ('r', 'p')
  AND n.nspname = 'shop'
  AND c.relowner <> 'shop_owner'::regrole;
```

## Мелочи, на которых спотыкаются

| Ситуация | Что происходит |
|---|---|
| Колонка `serial` / `bigserial` | Для вставки нужен `USAGE` на последовательность |
| Колонка `GENERATED … AS IDENTITY` | Хватает `INSERT` на таблицу |
| `INSERT … RETURNING id` | Нужен ещё `SELECT` на возвращаемые колонки |
| Функция `SECURITY DEFINER` | Выполняется с правами владельца, а вызвать её может любой, пока не отозван `EXECUTE` у `PUBLIC` |
| `default_transaction_read_only = on` у роли | Защита от случайности: пользователь снимет её одним `SET`. Запрещают права |
| Параметры роли (`ALTER ROLE … SET`) | Применяются при входе; `SET ROLE` их не подхватывает |

У функции `SECURITY DEFINER` фиксируют `search_path`, иначе вызывающий подставит в неё свои объекты:

```sql
ALTER FUNCTION shop.close_order(bigint) SET search_path = shop, pg_temp;
REVOKE EXECUTE ON FUNCTION shop.close_order(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION shop.close_order(bigint) TO shop_rw;
```

## Членство в ролях

С версии 16 у членства три независимых параметра:

| Параметр | Что даёт |
|---|---|
| `INHERIT` | Права группы действуют сразу |
| `SET` | Можно выполнить `SET ROLE` |
| `ADMIN` | Можно выдавать членство другим |

Для людей полезно `INHERIT FALSE, SET TRUE`: по умолчанию прав нет, повышение — осознанная команда.

```sql
GRANT shop_rw TO support_lead WITH INHERIT FALSE, SET TRUE;
```

`SELECT` под `support_lead` вернёт `permission denied`, после `SET ROLE shop_rw` — сработает.

`CREATEROLE` с версии 16 — уже не «почти суперпользователь»: управлять можно только ролями, на которые есть `ADMIN`,
то есть по умолчанию — созданными самостоятельно. До 16-й роль с `CREATEROLE` могла выдать себе почти любое членство.

## Предопределённые роли

| Роль | Кому |
|---|---|
| `pg_monitor` | Экспортёр метрик: статистика и настройки без суперпользователя |
| `pg_read_all_data` | Дамп, полная выгрузка: все таблицы, включая будущие. Для аналитика обычно слишком широко |
| `pg_maintain` (17+) | `VACUUM`, `ANALYZE`, `REINDEX` без владения таблицами |
| `pg_signal_backend` | Дежурному: отменить запрос или завершить сеанс |
| `pg_read_server_files`, `pg_write_server_files`, `pg_execute_server_program` | Никому из приложений: документация предупреждает, что через них можно получить права суперпользователя |

`pg_read_all_data` не обходит [RLS](../../../../security/access-control/row-level-security/index.md).

## Вход: `pg_hba.conf`

Права отвечают на вопрос «что можно», `pg_hba.conf` — «кто и откуда может подключиться».

```text
local    all   postgres                       peer
hostssl  shop  shop_app       10.20.0.0/16    scram-sha-256
hostssl  shop  shop_migrator  10.20.5.0/24    scram-sha-256
hostssl  shop  +shop_ro       10.30.0.0/24    scram-sha-256
```

- Действует **первая** подошедшая строка. Если пароль по ней не прошёл, следующие не проверяются. Нет подходящей —
  отказ.
- `+shop_ro` — любой член роли.
- `hostssl` не принимает соединение без TLS, `host` принимает оба варианта.
- `trust` пускает без пароля. В официальном Docker-образе так настроены локальные подключения внутри контейнера, поэтому
  проверка пароля через `docker exec … psql -h 127.0.0.1` ничего не проверяет.
- `md5` устарел и будет удалён, пароли хранят в `scram-sha-256` (значение `password_encryption` по умолчанию).
- Прочитать действующие правила и ошибки разбора — `SELECT * FROM pg_hba_file_rules`. Применить — `pg_reload_conf()`.

Пароль меняют через `\password` в `psql`: он отправляет готовый хеш. `ALTER ROLE … PASSWORD '…'` при
`log_statement = 'ddl'` попадает в журнал сервера открытым текстом.

## Удаление роли

`DROP ROLE` откажет, пока роль чем-то владеет или имеет права. В каждой базе, где они есть:

```sql
REASSIGN OWNED BY leaver TO shop_owner;
DROP OWNED BY leaver;
```

После этого — `DROP ROLE leaver`. Порядок важен: `DROP OWNED` **удаляет** объекты роли, поэтому сначала их передают.
`REASSIGN OWNED` права, выданные роли, не снимает — для этого и нужна вторая команда.

## Ревизия

```sql
SELECT rolname, rolsuper, rolcreaterole, rolbypassrls
FROM pg_roles
WHERE (rolsuper OR rolcreaterole OR rolbypassrls) AND rolname !~ '^pg_';

SELECT grantee, privilege_type
FROM information_schema.role_table_grants
WHERE table_schema = 'shop' AND table_name = 'orders'
ORDER BY grantee, privilege_type;

SELECT has_table_privilege('analyst', 'shop.orders', 'DELETE');
```

В `psql`: `\du` — роли, `\dp` — права на таблицы, `\ddp` — права по умолчанию, `\drds` — параметры ролей.

Буквы в `\dp`: `a` — `INSERT`, `r` — `SELECT`, `w` — `UPDATE`, `d` — `DELETE`, `D` — `TRUNCATE`, `x` — `REFERENCES`,
`t` — `TRIGGER`, `m` — `MAINTAIN`. Пустая колонка — не «прав нет», а «права по умолчанию»: всё у владельца.

## Как перевести работающий сервис

1. Создать `shop_owner` и группы, выдать группам права на существующие таблицы и права по умолчанию.
2. Передать таблицы: `ALTER TABLE … OWNER TO shop_owner`. Команда берёт `ACCESS EXCLUSIVE`, поэтому с
   [`lock_timeout`](../locks/index.md) и по одной таблице.
3. Перевести миграции на `shop_migrator`, выполнить пробную миграцию.
4. Перевести приложение на `shop_app` сначала на стенде: всплывут `TRUNCATE`, временные таблицы и DDL в рантайме.
5. Отобрать вход у старой роли через `NOLOGIN`, а не удалять сразу: откат — одна команда.

## См. также

- [Row-Level Security](../../../../security/access-control/row-level-security/index.md) — права на строки.
- [Least Privilege](../../../../security/access-control/least-privilege/index.md) — принцип.
- [Журнал событий безопасности](../../../../security/security-logging/index.md) — pgAudit и журнал действий.
- [Vault](../../../../infrastructure/secrets-management/vault/index.md) — временные учётные записи к базе.

## Источники

- [PostgreSQL: Database Roles](https://www.postgresql.org/docs/current/user-manag.html)
- [PostgreSQL: Privileges](https://www.postgresql.org/docs/current/ddl-priv.html)
- [PostgreSQL: ALTER DEFAULT PRIVILEGES](https://www.postgresql.org/docs/current/sql-alterdefaultprivileges.html)
- [PostgreSQL: Predefined Roles](https://www.postgresql.org/docs/current/predefined-roles.html)
- [PostgreSQL: The pg_hba.conf File](https://www.postgresql.org/docs/current/auth-pg-hba-conf.html)
