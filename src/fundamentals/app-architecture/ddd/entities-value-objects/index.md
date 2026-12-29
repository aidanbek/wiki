# Entities & Value Objects

Entity важна тем, *кто* это: клиент остаётся собой после смены имени и телефона. Value object важен тем, *что* это:
1500 тенге не отличаются от других 1500 тенге.

| | Entity | Value object |
|---|---|---|
| Равенство | по идентификатору | по всем полям |
| Изменение | меняется со временем | создаётся новый |
| Жизненный цикл | есть | нет |
| Где живёт | сама по себе или в агрегате | только внутри entity |
| Примеры | `Order`, `Seller` | `Money`, `Address`, `PhoneNumber`, `DateRange` |

Сомневаешься — бери value object: его проще тестировать и безопасно передавать. Выбор зависит от контекста: для магазина
адрес — значение, для службы доставки с историей и координатами — entity.

## Зачем value object

- Проверка в одном месте: созданный `PhoneNumber` уже верен.
- Тип защищает от перепутанных аргументов. `transfer(int $from, int $to, int $amount)` примет их в любом порядке.
- Операции рядом с данными: `Money::add()` не даст сложить тенге с долларами.

## Равенство в PHP и Go

**PHP.** `===` сравнивает экземпляры, поэтому два одинаковых `Money` не равны. `==` сравнивает поля нестрого: `'1'` и `1`
совпадут. Надёжнее метод `equals()`. Пример класса — в
[тактическом DDD](../tactical-in-practice/index.md).

**Go.** Struct из сравнимых полей сравнивается по значению:

```go
type Money struct {
	amount   int64
	currency string
}

a, b := Money{100, "KZT"}, Money{100, "KZT"}
fmt.Println(a == b)
fmt.Println(&a == &b)

seen := map[Money]int{a: 1}
seen[b]++
fmt.Println(len(seen), seen[a])
```

```text
true
false
1 2
```

- Value object передают по значению, entity — по указателю.
- Поля делают неэкспортируемыми, создают через `NewMoney`. Нулевое значение `Money{}` всё равно можно получить в обход
  конструктора, поэтому оно должно быть безвредным или легко узнаваемым.
- Срез, map или функция в поле лишают struct сравнения: `==` не скомпилируется, а через `any` даст панику
  `comparing uncomparable type`. Тогда пишут `Equal`.
- `time.Time` сравнивают методом `Equal`: `==` учитывает и часовой пояс.

## Как хранить value object

| Способ | Когда | Минусы |
|---|---|---|
| Колонки в таблице entity: `price_amount`, `price_currency` | по умолчанию: поиск, индексы, `CHECK` | больше колонок |
| `jsonb` | вложенная структура, которую читают целиком: снимок адреса | ограничения и индексы сложнее, миграция формата — на коде |
| Отдельная таблица | список значений: строки заказа | в базе появится технический id, в домен его не выносят |
| Одна колонка | одно значение: телефон, артикул | — |

Две колонки как один объект в Eloquent:

```php
final readonly class MoneyCast implements CastsAttributes
{
    public function get(Model $model, string $key, mixed $value, array $attributes): ?Money
    {
        return isset($attributes["{$key}_amount"])
            ? new Money((int) $attributes["{$key}_amount"], $attributes["{$key}_currency"])
            : null;
    }

    public function set(Model $model, string $key, mixed $value, array $attributes): array
    {
        if ($value !== null && ! $value instanceof Money) {
            throw new InvalidArgumentException('Expected Money');
        }

        return ["{$key}_amount" => $value?->amount, "{$key}_currency" => $value?->currency];
    }
}
```

```php
protected function casts(): array
{
    return ['price' => MoneyCast::class];
}
```

- `$offer->price` — объект `Money`, а в запросах используют настоящие колонки: `where('price_amount', '>', 100000)`.
- Правило «обе колонки заполнены или обе пусты» закрепляют в базе:
  `CHECK ((price_amount IS NULL) = (price_currency IS NULL))`.
- Массовый `update()` через построитель запросов cast обходит.
- Если конструктор ужесточили, старые строки могут перестать читаться. Сначала проверяют данные, потом меняют правило.

## Идентификатор entity

| | `bigint` из базы | UUIDv4 | UUIDv7, ULID |
|---|---|---|---|
| Когда известен | после `INSERT` | до сохранения | до сохранения |
| Размер | 8 байт | 16 байт | 16 байт |
| Порядок | по вставке | случайный | примерно по времени |
| Что раскрывает | число записей | ничего | время создания |

Вставка 2 млн строк одним запросом в таблицу с первичным ключом и одной колонкой, PostgreSQL 17, настройки по умолчанию:

| Ключ | Время | WAL | Индекс |
|---|---|---|---|
| `bigint` | 2,1 с | 264 МБ | 43 МБ |
| UUIDv7 | 2,0 с | 297 МБ | 60 МБ |
| UUIDv4 | 5,4 с | 325 МБ | 78 МБ |

Случайные ключи попадают в разные страницы индекса, поэтому вставка медленнее, а страницы заполнены хуже. Прогон один,
на маленькой таблице. Когда индекс не помещается в память, разница растёт.

Когда создавать идентификатор:

- **До сохранения**, если он нужен событию, дочерним объектам или повтору запроса. Агрегат сразу полный, `null` в `id` не
  бывает.
- **В базе**, если entity создаётся одним простым `INSERT` и наружу до этого не видна.

Практика:

- Внешний мир и новые агрегаты — UUIDv7. В Laravel 13 трейт `HasUuids` создаёт именно его, в PostgreSQL 18 есть функция
  `uuidv7()`.
- Тип колонки — `uuid`, а не `varchar(36)`: 16 байт против 37.
- Если время создания — секрет, наружу отдают UUIDv4 отдельной колонкой.
- Непредсказуемый идентификатор не заменяет [проверку прав](../../../../security/application-security/authorization/index.md).
- Номер заказа для человека — отдельное поле. Его формат меняется, идентификатор — нет.
- Артикул, ИИН и телефон первичным ключом не делают: их исправляют и переиспользуют.

Чтобы не перепутать идентификаторы разных сущностей, их оборачивают в типы `OrderId` и `SellerId`. В PHP это отдельные
классы, в Go — `type OrderID uuid.UUID`.

## Ошибки

| Ошибка | Последствие |
|---|---|
| Value object с сеттером | изменение видно всем, кто держит ссылку |
| Обёртка над каждым `string` | лишний код, правил внутри нет |
| `float` для денег | ошибки округления |
| Строка заказа ссылается на текущую цену товара | старый заказ меняет сумму |

## Проверка примеров

Go 1.27, cast — тест на Laravel 13.49 и PostgreSQL 17, замер вставки — PostgreSQL 17.11. UUIDv7 в замере создавала
SQL-функция, время в нём росло на миллисекунду каждые 10 строк.

## Источники

- [Eric Evans, Domain-Driven Design Reference (2015)](https://www.domainlanguage.com/wp-content/uploads/2016/05/DDD_Reference_2015-03.pdf)
- [RFC 9562, UUID](https://www.rfc-editor.org/rfc/rfc9562.html)
- [PostgreSQL 18, UUID Functions](https://www.postgresql.org/docs/18/functions-uuid.html)
- [Laravel, Eloquent: Mutators & Casting](https://laravel.com/docs/13.x/eloquent-mutators)
- [The Go Programming Language Specification, Comparison operators](https://go.dev/ref/spec#Comparison_operators)
