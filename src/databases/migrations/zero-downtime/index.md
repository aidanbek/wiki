# Zero-Downtime Migrations

Изменение схемы без остановки приложения. Мешают две вещи: блокировка таблицы и несовместимость со старым кодом, который
ещё работает. Первую решает выбор операции, вторую — разбиение на шаги.

Почему даже мгновенный `ALTER TABLE` может остановить сервис и зачем нужен `lock_timeout`, разобрано в
[блокировках PostgreSQL](../../relational/postgres/locks/index.md). Здесь — рецепты.

## Что переписывает таблицу

Проверено на PostgreSQL 19: сравнивался файл таблицы до и после команды.

| Операция | Перезапись | Блокировка |
|---|---|---|
| `ADD COLUMN` без `DEFAULT` или с константой | нет | `ACCESS EXCLUSIVE`, миллисекунды |
| `ADD COLUMN ... DEFAULT now()` | нет, значение вычисляется один раз | то же |
| `ADD COLUMN ... DEFAULT gen_random_uuid()` | **да** | на всё время перезаписи |
| Генерируемая колонка `STORED` | **да** | на всё время перезаписи |
| Генерируемая колонка `VIRTUAL` (PostgreSQL 18+) | нет | миллисекунды |
| `varchar(50)` → `varchar(100)` или `text` | нет | миллисекунды |
| `text` → `varchar(100)` | **да** | на всё время перезаписи |
| `numeric(10,2)` → `numeric(12,2)` | нет | миллисекунды |
| `numeric(12,2)` → `numeric(12,4)` | **да** | на всё время перезаписи |
| `int` → `bigint` | **да** | на всё время перезаписи |
| `timestamp` → `timestamptz` | нет, если часовой пояс сессии UTC | миллисекунды |
| `DROP COLUMN` | нет, место освобождается постепенно | миллисекунды |

Перезапись под `ACCESS EXCLUSIVE` запрещает и чтение. На большой таблице такие операции заменяют рецептами ниже.

## Expand-Contract

1. **Expand**: добавить новое, не трогая старое.
2. **Migrate**: писать в обе формы, перенести старые строки.
3. **Switch**: читать из нового.
4. **Contract**: удалить старое, когда им не пользуется ни код, ни отчёты, ни выгрузки.

Между шагами проходит релиз. До шага 4 откат кода безопасен.

## Рецепты

### Внешний ключ

```sql
ALTER TABLE orders ADD CONSTRAINT orders_customer_fk
    FOREIGN KEY (customer_id) REFERENCES customers (id) NOT VALID;

ALTER TABLE orders VALIDATE CONSTRAINT orders_customer_fk;
```

| Шаг | Блокировка `orders` | Блокировка `customers` | Запись |
|---|---|---|---|
| Обычный `ADD FOREIGN KEY` | `SHARE ROW EXCLUSIVE` на всю проверку | то же | стоит в обеих таблицах |
| `NOT VALID` | `SHARE ROW EXCLUSIVE` на миллисекунды | то же | почти не замечает |
| `VALIDATE` | `SHARE UPDATE EXCLUSIVE` | `ROW SHARE` | работает |

- На 3 млн строк `NOT VALID` занял 1 мс, проверка — 0,75 с. Обычный вариант держал запись те же 0,73 с.
- Команды выполняют в разных транзакциях, иначе блокировка первой продержится до конца второй.
- `NOT VALID` не значит «не работает»: новые строки проверяются сразу.
- Если есть «сироты», `VALIDATE` упадёт и назовёт ключ. Данные чинят и повторяют.
- Индекс на `orders.customer_id` PostgreSQL сам не создаёт. Без него удаление клиента сканирует всю `orders`.

В Laravel: `$table->foreign('customer_id')->references('id')->on('customers')->notValid()`. Проверка — отдельной миграцией
через `DB::statement`.

### NOT NULL

PostgreSQL 18 и новее:

```sql
ALTER TABLE orders ADD CONSTRAINT orders_customer_nn NOT NULL customer_id NOT VALID;
ALTER TABLE orders VALIDATE CONSTRAINT orders_customer_nn;
```

До версии 18 — через `CHECK`:

```sql
ALTER TABLE orders ADD CONSTRAINT orders_customer_nn CHECK (customer_id IS NOT NULL) NOT VALID;
ALTER TABLE orders VALIDATE CONSTRAINT orders_customer_nn;
ALTER TABLE orders ALTER COLUMN customer_id SET NOT NULL;
ALTER TABLE orders DROP CONSTRAINT orders_customer_nn;
```

С PostgreSQL 12 `SET NOT NULL` видит проверенный `CHECK` и таблицу не сканирует. До первого шага код уже должен заполнять
колонку, а старые строки — быть перенесены.

### Индекс

```php
return new class extends Migration
{
    public $withinTransaction = false;

    public function up(): void
    {
        DB::statement('SET lock_timeout = 0');
        DB::statement('DROP INDEX CONCURRENTLY IF EXISTS orders_customer_idx');
        DB::statement('CREATE INDEX CONCURRENTLY orders_customer_idx ON orders (customer_id)');
    }
};
```

- `CONCURRENTLY` не работает в транзакции, отсюда `$withinTransaction = false`.
- Если построение упало, остаётся невалидный индекс. Он замедляет запись, но не ускоряет чтение, а повтор миграции падает
  с `relation already exists`. Поэтому сначала `DROP ... IF EXISTS`.
- `CREATE INDEX CONCURRENTLY IF NOT EXISTS` опаснее: он молча примет невалидный индекс за готовый.
- `lock_timeout` здесь отключают: `CONCURRENTLY` ждёт старые транзакции, и таймаут оставит после себя тот же невалидный
  индекс.
- В Laravel 13 есть и `$table->index('customer_id')->online()`.

Найти невалидные индексы:

```sql
SELECT indexrelid::regclass FROM pg_index WHERE NOT indisvalid;
```

### Переименование колонки

`RENAME COLUMN` мгновенный, но старый код упадёт на первом же запросе. Без простоя это expand-contract, а пока работают обе
версии, колонки синхронизирует код или триггер:

```sql
ALTER TABLE users ADD COLUMN phone_number text;

CREATE FUNCTION users_phone_sync() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        NEW.phone_number := coalesce(NEW.phone_number, NEW.phone);
        NEW.phone := NEW.phone_number;
    ELSIF NEW.phone_number IS DISTINCT FROM OLD.phone_number THEN
        NEW.phone := NEW.phone_number;
    ELSIF NEW.phone IS DISTINCT FROM OLD.phone THEN
        NEW.phone_number := NEW.phone;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER users_phone_sync BEFORE INSERT OR UPDATE ON users
    FOR EACH ROW EXECUTE FUNCTION users_phone_sync();
```

| Релиз | База | Код |
|---|---|---|
| 1 | колонка, триггер, [backfill](../data-migration/index.md) | старый |
| 2 | — | читает и пишет `phone_number` |
| 3 | удалить триггер и `phone` | — |

- Триггер надёжнее двойной записи в коде: он ловит массовые `update()`, консольные скрипты и старые поды.
- Если один запрос меняет обе колонки по-разному, побеждает новая.
- Перед удалением `phone` проверяют отчёты, выгрузки, CDC и представления.
- Чаще всего дешевле не переименовывать: в коде имя меняет маппинг, в базе остаётся старое.

### Переименование таблицы

Для простой таблицы хватает представления со старым именем, созданного в той же транзакции:

```sql
BEGIN;
SET LOCAL lock_timeout = '3s';
ALTER TABLE users RENAME TO customers;
CREATE VIEW users AS SELECT * FROM customers;
COMMIT;
```

Представление над одной таблицей обновляемое: `INSERT`, `UPDATE` и `DELETE` старого кода проходят. Права на него выдают
отдельно. Когда старого кода не осталось, представление удаляют.

### Смена типа: `int` → `bigint`

Ключ типа `int` заканчивается на 2 147 483 647. Готовиться начинают примерно с половины: перенос занимает недели.

```sql
ALTER TABLE events ADD COLUMN id_new bigint NOT NULL DEFAULT 0;

CREATE FUNCTION events_id_sync() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.id_new := NEW.id;
    RETURN NEW;
END $$;

CREATE TRIGGER events_id_sync BEFORE INSERT OR UPDATE ON events
    FOR EACH ROW EXECUTE FUNCTION events_id_sync();
```

Затем backfill пачками и уникальный индекс:

```sql
CREATE UNIQUE INDEX CONCURRENTLY events_id_new ON events (id_new);
```

Переключение — одна короткая транзакция:

```sql
BEGIN;
SET LOCAL lock_timeout = '3s';
DROP TRIGGER events_id_sync ON events;
ALTER TABLE events DROP CONSTRAINT events_pkey;
ALTER TABLE events ALTER COLUMN id DROP IDENTITY;
ALTER TABLE events RENAME COLUMN id TO id_old;
ALTER TABLE events RENAME COLUMN id_new TO id;
ALTER TABLE events ALTER COLUMN id_old DROP NOT NULL;
ALTER TABLE events ALTER COLUMN id DROP DEFAULT;
ALTER TABLE events ADD CONSTRAINT events_pkey PRIMARY KEY USING INDEX events_id_new;
ALTER TABLE events ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY;
SELECT setval(pg_get_serial_sequence('events', 'id'), (SELECT max(id) FROM events));
COMMIT;
```

- На 1 млн строк переключение заняло около 10 мс, backfill — 3 с.
- `NOT NULL DEFAULT 0` в первом шаге нужен, чтобы первичный ключ не сканировал таблицу в поисках `NULL`. Перед
  переключением проверяют, что нулей не осталось.
- Колонки, которые ссылаются на этот ключ, меняют так же и заранее, иначе переполнятся они. Их внешние ключи пересоздают.
- Код на 64-битном PHP разницы не заметит. Проверяют Go (`int32`), JavaScript-клиентов и форматы обмена.

## MySQL

Часть `ALTER TABLE` в InnoDB выполняется на месте или мгновенно; `ALGORITHM=INSTANT` или `LOCK=NONE` в команде заставляют
её упасть, а не заблокировать таблицу. Для остального есть gh-ost и pt-online-schema-change: они строят копию таблицы и
подменяют её. Запуском не проверено.

## Чек-лист

- [ ] Операция не переписывает таблицу либо заменена рецептом.
- [ ] Стоит `lock_timeout`, упавшую миграцию можно запустить повторно.
- [ ] Нет переноса данных в одной транзакции с DDL.
- [ ] Предыдущая версия кода работает с новой схемой.
- [ ] Удаление старого — отдельным MR после подтверждения.

## Проверка примеров

PostgreSQL 19.0 в контейнере: перезапись и блокировки, внешний ключ на 3 млн строк, триггер, представление, смена типа ключа
на 1 млн строк. Миграции — Laravel 13.49. Времена — один прогон на машине без нагрузки, важен порядок, а не точное число.

## См. также

- [Блокировки PostgreSQL](../../relational/postgres/locks/index.md) — очередь, режимы, диагностика.
- [Zero-downtime deployment](../../../infrastructure/deployment/strategies/zero-downtime/index.md) — выкладка кода.
- [Change management](../../../operational-excellence/change-management/index.md) — план отката и точка невозврата.

## Источники

- [PostgreSQL: ALTER TABLE](https://www.postgresql.org/docs/current/sql-altertable.html)
- [PostgreSQL: CREATE INDEX](https://www.postgresql.org/docs/current/sql-createindex.html)
- [Laravel 13: Migrations](https://laravel.com/docs/13.x/migrations)
