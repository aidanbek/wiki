# Isolation Levels

Уровень изоляции определяет, какие следы параллельных транзакций видны вашей. Названия у СУБД общие, поведение разное,
поэтому ниже — что происходит в PostgreSQL и MySQL на самом деле.

| Аномалия | PG Read Committed | PG Repeatable Read | PG Serializable | MySQL Repeatable Read |
|---|---|---|---|---|
| Dirty read | нет | нет | нет | нет |
| Non-repeatable read | да | нет | нет | нет для обычного `SELECT` |
| Phantom read | да | нет | нет | нет для обычного `SELECT` |
| Lost update | да | ошибка `40001` | ошибка `40001` | **да** |
| Write skew | да | **да** | ошибка `40001` | да |

По умолчанию в PostgreSQL — Read Committed, в MySQL — Repeatable Read. Read Uncommitted в PostgreSQL работает как Read
Committed.

## Потерянное обновление

Обе транзакции прочитали баланс 100. A списывает 10, B — 20. Должно остаться 70.

| Шаг | A | B |
|---|---|---|
| 1 | `SELECT balance` → 100 | |
| 2 | | `SELECT balance` → 100 |
| 3 | `UPDATE ... SET balance = 90` | |
| 4 | `COMMIT` | |
| 5 | | `UPDATE ... SET balance = 80` |
| 6 | | `COMMIT` |

| | Итог | Что получила B |
|---|---|---|
| PostgreSQL, Read Committed | 80, списание A пропало | успех |
| PostgreSQL, Repeatable Read | 90 | `could not serialize access due to concurrent update` |
| MySQL, Repeatable Read | 80, списание A пропало | успех |

MySQL на Repeatable Read ведёт себя неожиданно: обычный `SELECT` в B показывает старые 100, а `SELECT ... FOR UPDATE` в той
же транзакции — уже 90. Блокирующее чтение и `UPDATE` работают с последней версией, а не со снимком.

Как защититься:

| Способ | Когда |
|---|---|
| `UPDATE ... SET balance = balance - 20 WHERE balance >= 20` | вычисление помещается в SQL. Лучший вариант |
| `SELECT ... FOR UPDATE` | решение принимает код, конфликты частые |
| [Версия строки](../../relational/postgres/locks/index.md#Оптимистичная-блокировка) | между чтением и записью есть пользователь или внешний вызов |
| Repeatable Read и повтор | несколько строк, конфликты редкие, только PostgreSQL |

## Write skew

Правило: дежурит хотя бы один врач. Дежурят двое, оба одновременно уходят.

```sql
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT count(*) FROM doctors WHERE on_call;
UPDATE doctors SET on_call = false WHERE id = 1;
COMMIT;
```

Вторая транзакция делает то же с `id = 2`. Каждая видит двоих и меняет **свою** строку, поэтому конфликта записи нет. Обе
фиксируются, не дежурит никто. На Serializable одна из них получает при `COMMIT`:

```text
ERROR:  40001: could not serialize access due to read/write dependencies among transactions
HINT:  The transaction might succeed if retried.
```

То же правило в магазине: «не больше трёх активных акций у продавца», «сумма заказов не выше кредитного лимита».

Без Serializable блокируют общую строку: `SELECT ... FOR UPDATE` продавца перед подсчётом его акций. Блокировать сами акции
недостаточно: новую строку заблокировать нельзя, её ещё нет.

## Serializable в PostgreSQL

- Никого не блокирует, а отменяет опасные комбинации. Поэтому без повтора транзакций его не включают.
- Ошибка может прийти на любом операторе, включая `COMMIT`.
- Работает, только если на этом уровне идут **все** транзакции, которые трогают эти данные.
- Чем короче транзакции и точнее индексы, тем меньше ложных отмен.

```php
DB::transaction(function () use ($doctorId) {
    DB::statement('SET TRANSACTION ISOLATION LEVEL SERIALIZABLE');

    if (Doctor::where('on_call', true)->count() < 2) {
        throw new LastDoctorOnCall();
    }

    Doctor::whereKey($doctorId)->update(['on_call' => false]);
}, attempts: 5);
```

`SET TRANSACTION` должен быть первым оператором. Какие ошибки повторять, а какие нет — в
[блокировках](../../relational/postgres/locks/index.md#Какие-ошибки-повторять).

## Что выбрать

1. Оставить уровень по умолчанию и писать атомарные `UPDATE`.
2. Правило про одну строку — блокировка или версия.
3. Правило про набор строк — ограничение базы (`UNIQUE`, `EXCLUDE`), если выражается; затем блокировка общей строки; затем
   Serializable.
4. Отчёту из нескольких запросов нужна единая картина — Repeatable Read с `READ ONLY`.

## Проверка примеров

Потерянное обновление и write skew воспроизведены двумя параллельными сессиями на PostgreSQL 17 и MySQL 8.4. Для MySQL
проверен только lost update, остальные его ячейки — по памяти. Пример на Laravel 13.49 запущен двумя процессами: первый
зафиксировал, второй получил `40001`, повторил и увидел одного дежурного.

## См. также

- [MVCC](../../relational/postgres/mvcc/index.md) — как устроены снимки.
- [Блокировки](../../relational/postgres/locks/index.md) — `FOR UPDATE`, deadlock, повторы.
- [MySQL](../../relational/mysql/index.md) — gap-блокировки.

## Источники

- [PostgreSQL: Transaction Isolation](https://www.postgresql.org/docs/current/transaction-iso.html)
