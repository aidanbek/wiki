# OLTP-моделирование

Решения, которые принимают почти в каждой таблице операционной базы. Почти все они дешёвые в начале и дорогие потом.

## Первичный ключ

| Ключ | Когда |
|---|---|
| `bigint GENERATED ... AS IDENTITY` | внутренняя таблица, `id` наружу не важен |
| UUIDv7 | `id` нужен до вставки, создаётся в нескольких местах, виден снаружи |
| Естественный (код страны, валюта) | значение стандартное и не меняется |
| Составной | таблица связи: `(order_id, product_id)` |

- `int` для новых таблиц не берут: [переход на `bigint`](../../migrations/zero-downtime/index.md) — отдельный проект.
- `uuidv7()` встроена с PostgreSQL 18. Замеры вставки и размера — в
  [идентификаторе entity](../../../fundamentals/app-architecture/ddd/entities-value-objects/index.md).
- Суррогатный ключ не отменяет уникальность: артикулу у продавца нужен `UNIQUE (seller_id, sku)`, иначе появятся дубли с
  разными `id`.

## Деньги

```sql
CREATE TABLE payments (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    amount bigint NOT NULL CHECK (amount > 0),
    currency char(3) NOT NULL
);
```

| Тип | Оценка |
|---|---|
| `bigint` в минимальных единицах | точно и быстро; число знаков у валют разное: у иены 0, у динара 3 |
| `numeric(19,4)` | точно, удобно для курсов и долей копейки |
| `double precision` | нельзя: десять раз по 0,1 дают 0,9999999999999999 |
| `money` | привязан к `lc_monetary` сервера, валюту не хранит |

PDO возвращает `numeric` строкой. Приведение к `float` в PHP вернёт ту же ошибку, поэтому считают через `BcMath` или целые.
Сумма без валюты рядом — будущая миграция.

## Время

- Момент события — `timestamptz`. Он хранит точку во времени, а не пояс.
- Будущее событие по местному времени («доставка 15 января в 10:00») — `timestamp` и имя пояса отдельно: правила поясов
  меняются.
- Дата без времени (день рождения) — `date`.

## Статус

`text` с `CHECK` проще всего менять. `ENUM` компактнее, но значение из него не удалить. Справочник с внешним ключом нужен,
когда у статуса есть атрибуты или его правят в админке.

```sql
ALTER TABLE orders ADD CONSTRAINT orders_status_chk
    CHECK (status IN ('new', 'paid', 'shipped', 'cancelled')) NOT VALID;
```

Рядом со статусом хранят время перехода: `paid_at`, `shipped_at`. Если переходов много — таблица истории.

## Мягкое удаление

`deleted_at` кажется бесплатным, но каждый запрос теперь обязан о нём помнить.

```sql
CREATE UNIQUE INDEX users_email_live ON users (email) WHERE deleted_at IS NULL;
```

- Обычный `UNIQUE (email)` не даст зарегистрироваться заново после удаления.
- `UNIQUE (email, deleted_at)` не работает совсем: `NULL` не равен `NULL`, и две живые строки с одним адресом проходят.
- Внешние ключи не знают про `deleted_at`: у удалённого покупателя остаются заказы.
- Сырой SQL и отчёты обходят глобальный scope Eloquent.
- Требование удалить персональные данные так не выполняется.

| Зачем хотят | Что подходит |
|---|---|
| Вернуть случайно удалённое | `deleted_at` и физическое удаление через 30 дней |
| Знать, кто удалил | журнал изменений |
| Скрыть из каталога | статус `archived`: это не удаление |
| Хранить для отчётности | архивная таблица |

## История изменений

| Вопрос | Модель |
|---|---|
| Какой была цена в момент заказа? | копия цены в строке заказа |
| Какая цена действовала 1 марта? | строки с периодом действия |
| Кто и когда менял карточку? | журнал: кто, когда, было, стало |
| Нужно восстановить любое состояние? | [event sourcing](../../../fundamentals/app-architecture/event-sourcing/index.md) |

### Периоды действия

С PostgreSQL 18 база сама запрещает пересечения:

```sql
CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE TABLE prices (
    product_id bigint NOT NULL,
    amount bigint NOT NULL,
    currency char(3) NOT NULL,
    valid tstzrange NOT NULL,
    PRIMARY KEY (product_id, valid WITHOUT OVERLAPS)
);
```

Вторая открытая цена упадёт с `conflicting key value violates exclusion constraint`. Новую цену вводят в одной транзакции:

```sql
BEGIN;
UPDATE prices SET valid = tstzrange(lower(valid), '2026-12-01')
WHERE product_id = 1 AND upper_inf(valid);
INSERT INTO prices VALUES (1, 1300, 'KZT', '[2026-12-01,)');
COMMIT;

SELECT amount FROM prices WHERE product_id = 1 AND valid @> '2026-03-01'::timestamptz;
```

До версии 18 то же даёт `EXCLUDE USING gist (product_id WITH =, valid WITH &&)`.

Журнал пишут триггером или приложением. Триггер ловит всё, но не знает пользователя: его передают через
`set_config('app.user_id', ..., true)`.

## JSONB или колонки

| В колонку | В JSONB |
|---|---|
| участвует в `WHERE`, `JOIN`, сортировке | только показывают |
| есть у всех строк | у каждой категории свой набор |
| нужны тип, `NOT NULL`, внешний ключ | чужая структура: ответ платёжной системы |

У выражений из JSONB нет статистики, и планировщик угадывает. 200 тысяч строк, значение `common` у 99,9 %:

| Условие | Оценка | На самом деле |
|---|---|---|
| `attrs->>'status' = 'common'` | 1000 | 199 800 |
| `status = 'common'` | 199 773 | 199 800 |

Ошибка в 200 раз портит выбор соединения. Исправляют индексом по выражению, `CREATE STATISTICS` по выражению или
генерируемой колонкой. Кроме того, изменение одного ключа переписывает
[весь документ](../../relational/postgres/mvcc/index.md).

## Мультиарендность

| Модель | Изоляция | Миграции | Подходит |
|---|---|---|---|
| `tenant_id` в каждой таблице | слабая, держится на коде или RLS | одна | много небольших клиентов |
| Схема на клиента | средняя | по числу клиентов | десятки |
| База на клиента | сильная | по числу клиентов | крупные клиенты, требования закона |

Для `tenant_id`:

- Он стоит первым в составных индексах и входит во внешние ключи. Тогда строка одного клиента не сошлётся на чужую:

```sql
CREATE TABLE parents (
    id bigint PRIMARY KEY,
    tenant_id bigint NOT NULL,
    UNIQUE (tenant_id, id)
);
CREATE TABLE children (
    id bigint PRIMARY KEY,
    tenant_id bigint NOT NULL,
    parent_id bigint NOT NULL,
    FOREIGN KEY (tenant_id, parent_id) REFERENCES parents (tenant_id, id)
);
```

- Row Level Security — вторая линия защиты, если в запросе забыли условие:

```sql
ALTER TABLE documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE documents FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant ON documents
    USING (tenant_id = nullif(current_setting('app.tenant_id', true), '')::bigint);
```

Без установленного `app.tenant_id` запрос вернёт ноль строк, вставка чужой строки упадёт.

- Значение ставят через `set_config('app.tenant_id', ..., true)`, то есть до конца транзакции. Сессионное за PgBouncer
  достанется чужому запросу.
- Суперпользователь и роль с `BYPASSRLS` политику обходят, владелец таблицы — тоже, если нет `FORCE`.

## Чек-лист новой таблицы

- [ ] Ключ `bigint` или UUIDv7, естественная уникальность — отдельным `UNIQUE`.
- [ ] Всё, что обязательно, — `NOT NULL`.
- [ ] Деньги целым или `numeric`, рядом валюта. Время — `timestamptz`.
- [ ] Индексы на внешних ключах, по которым удаляют или соединяют.
- [ ] Известно, сколько строк будет через год и когда их удалять.

## Проверка примеров

PostgreSQL 19: сложение `float`, частичная уникальность, `WITHOUT OVERLAPS`, оценки для JSONB, составной внешний ключ, RLS
от роли без прав владельца. Поведение PDO и схемы «на клиента» не запускались.

## См. также

- [Блокировки](../../relational/postgres/locks/index.md) — версия строки и конкурентные изменения.
- [Роли и права](../../relational/postgres/roles-and-privileges/index.md).
- [RBAC](../../../security/access-control/rbac/index.md).

## Источники

- [PostgreSQL: Constraints](https://www.postgresql.org/docs/current/ddl-constraints.html)
- [PostgreSQL: Row Security Policies](https://www.postgresql.org/docs/current/ddl-rowsecurity.html)
- [PostgreSQL: Monetary Types](https://www.postgresql.org/docs/current/datatype-money.html)
