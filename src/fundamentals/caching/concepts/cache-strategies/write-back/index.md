# Write-behind (write-back)

Запись принимается в быстрое хранилище и подтверждается клиенту, а в базу попадает позже — пачкой, по таймеру
или по объёму. Выигрыш: запись стоит одну команду Redis, а сотни мелких изменений одной строки превращаются в
один `UPDATE`. Цена: между подтверждением и сбросом единственная копия изменения лежит в памяти.

Примеры Redis-команд приведены по памяти и не запускались.

## Механика

```text
запрос:    HINCRBY views:pending 42 1            → ответ клиенту
сброс:     RENAME views:pending views:flushing   → HGETALL → UPDATE пачкой → DEL views:flushing
```

Счётчик просмотров товаров:

```php
<?php

declare(strict_types=1);

namespace App\Catalog;

use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Redis;

final class ProductViews
{
    private const PENDING = 'views:pending';
    private const FLUSHING = 'views:flushing';

    public function hit(int $productId): void
    {
        Redis::hincrby(self::PENDING, (string) $productId, 1);
    }

    public function flush(): void
    {
        if (! Redis::exists(self::FLUSHING)) {
            if (! Redis::exists(self::PENDING)) {
                return;
            }

            Redis::rename(self::PENDING, self::FLUSHING);
        }

        $counts = Redis::hgetall(self::FLUSHING);

        DB::transaction(function () use ($counts): void {
            foreach ($counts as $productId => $count) {
                DB::table('products')->where('id', (int) $productId)->increment('views', (int) $count);
            }
        });

        Redis::del(self::FLUSHING);
    }
}
```

`flush` запускает планировщик раз в минуту, в одном экземпляре (`onOneServer`, `withoutOverlapping`).

- `RENAME` атомарен: инкременты, пришедшие после него, создают новый `views:pending` и в текущую пачку не
  попадают.
- Если предыдущий сброс упал, `views:flushing` остался, и следующий запуск сначала досылает его.
- Между коммитом и `DEL` есть окно: при падении в нём пачка применится дважды. Для счётчика просмотров это
  приемлемо; где нет — идентификатор пачки записывают в базу в той же транзакции и проверяют перед применением.
- В Redis Cluster оба ключа должны попасть в один слот (hash tag: `{views}:pending`, `{views}:flushing`).

## Что теряется и когда

| Сбой | Потеря |
|---|---|
| рестарт Redis без персистентности | всё, что накоплено с последнего сброса |
| рестарт с AOF `everysec` | до секунды записей |
| переключение на реплику | записи, не успевшие реплицироваться |
| вытеснение ключа при `allkeys-*` | вся накопленная пачка |
| сброс не работает (упал планировщик, база недоступна) | ничего, но буфер растёт, а база отстаёт всё сильнее |

Следствия: буфер write-behind держат в инстансе без вытеснения (`noeviction`), отдельно от кэша (см.
[почему кэш и очереди не живут в одном инстансе](../../../../../databases/nosql/key-value/redis/memory-and-eviction/index.md));
требования к сохранности — как в
[персистентности Redis](../../../../../databases/nosql/key-value/redis/persistence/index.md); возраст самой
старой несброшенной записи и размер буфера выводят в метрики с алертом.

## Другие следствия

- **Чтение из базы видит прошлое.** Отчёт, поиск, другой сервис читают значение без несброшенной части. Кто
  должен видеть актуальное, читает сумму базы и буфера.
- **Ошибка базы обнаруживается после ответа клиенту.** Нарушение ограничения, удалённая строка, deadlock при
  сбросе — сообщить об этом уже некому. Поэтому write-behind применяют к записям, которые не могут быть
  отклонены: приращениям, «последнему значению».
- **Порядок.** Пачка схлопывает историю: из десяти изменений останется сумма или последнее.

## Когда брать

- Счётчики и телеметрия: просмотры, клики, время последней активности.
- Частые перезаписи одного значения, из которых важна последняя (позиция, черновик).
- Сглаживание пиков записи, когда база не выдерживает поток мелких транзакций.

Не брать для денег, заказов, остатков и всего, где подтверждённая запись обязана пережить сбой. Если нужна и
скорость, и сохранность, запись кладут в журнал с подтверждением — очередь с персистентностью или таблицу
[outbox](../../../../../distributed-systems/distributed-transactions/outbox/index.md), — а не в кэш.

## См. также

- [Стратегии: сравнение и выбор](../index.md).
- [Write-through](../write-through/index.md) — синхронный вариант.
- [Pub/Sub, списки и Streams](../../../../../databases/nosql/key-value/redis/pubsub-and-streams/index.md) —
  Streams как буфер с подтверждениями.
- [Команды и атомарность](../../../../../databases/nosql/key-value/redis/commands-and-atomicity/index.md).

## Источники

- [Redis: RENAME](https://redis.io/docs/latest/commands/rename/)
- [Redis: HINCRBY](https://redis.io/docs/latest/commands/hincrby/)
- [Redis persistence](https://redis.io/docs/latest/operate/oss_and_stack/management/persistence/)
