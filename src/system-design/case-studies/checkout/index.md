# Кейс: оформление заказа

Покупатель оформляет корзину, товар резервируется, деньги списывает внешний платёжный провайдер. Трудность не в
нагрузке, а в том, что база и провайдер не могут участвовать в одной транзакции.

SQL выполнен на PostgreSQL 17, классы проверены тестом на Laravel 13.49 (декабрь 2026).

## Требования

- Оформить заказ из нескольких предложений, оплатить, получить подтверждение или возврат.
- Неоплаченный заказ через 15 минут отменяется, товар возвращается в продажу.
- **Не делаем:** частичную оплату, доставку, возврат товара.

Инварианты:

1. Остаток не бывает отрицательным.
2. Одно нажатие — один заказ и одно списание, даже при повторе запроса.
3. Деньги либо соответствуют подтверждённому заказу, либо возвращаются.

## Оценка

Из [примера](../../estimation/index.md): до одного заказа в секунду в пик. Одна база справится с запасом в тысячи раз.
Опасность — распродажа, когда все покупают один товар.

## API

```text
POST /orders            Idempotency-Key: <uuid>   → 201 {id, status: awaiting_payment, payment_url}
GET  /orders/{id}                                 → 200 {status}
POST /webhooks/payment                            → 204
```

Результат оплаты приходит вебхуком. Возврат покупателя на страницу «спасибо» ничего не доказывает: её можно открыть
руками или не дойти до неё.

## Модель данных

```sql
CREATE TABLE offers (
    id bigint PRIMARY KEY,
    price bigint NOT NULL,
    stock int NOT NULL CHECK (stock >= 0)
);

CREATE TABLE orders (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    buyer_id bigint NOT NULL,
    status text NOT NULL,
    amount bigint NOT NULL,
    deadline_at timestamptz NOT NULL,
    payment_id text,
    idempotency_key uuid NOT NULL,
    UNIQUE (buyer_id, idempotency_key)
);

CREATE TABLE reservations (
    order_id bigint NOT NULL REFERENCES orders,
    offer_id bigint NOT NULL REFERENCES offers,
    qty int NOT NULL CHECK (qty > 0),
    PRIMARY KEY (order_id, offer_id)
);

CREATE INDEX ON orders (deadline_at) WHERE status = 'awaiting_payment';
```

Таблица [outbox](../../../distributed-systems/distributed-transactions/outbox/index.md) — рядом, в той же базе.

## Развилка 1: как резервировать

Остаток 50, двести попыток купить по одной штуке в 20 соединений; в первом варианте между чтением и записью пауза
1 мс, как у кода приложения:

| Способ | Продано | Остаток после |
|---|---|---|
| `SELECT stock`, проверка в коде, `UPDATE stock = :stock - 1` | **200** | 40 |
| `UPDATE … SET stock = stock - 1 WHERE stock >= 1` | 50 | 0 |

В первом случае ни одной ошибки не было, `CHECK` тоже не сработал: каждый записывал правдоподобное значение поверх
чужого. Условие в `UPDATE` проверяется уже под блокировкой строки.

Когда резервировать:

| Момент | Плюс | Минус |
|---|---|---|
| В корзине | Товар не уведут | Брошенные корзины держат остаток |
| **При оформлении, со сроком** | Держим только намерение купить | Нужна отмена по сроку |
| После оплаты | Проще всего | Возвраты, когда товара не хватило |

Выбрано второе.

## Развилка 2: платёж и транзакция

Вызов провайдера внутри транзакции держит блокировки остатков секундами, а при таймауте неизвестно, списаны ли
деньги. Поэтому заказ — [сага](../../../distributed-systems/distributed-transactions/saga-pattern/index.md): локальные
транзакции и явные состояния.

```text
                  оплата пришла            продавец подтвердил
awaiting_payment ───────────────► paid ──────────────────────► confirmed
       │                            │
       │ срок истёк                 │ продавец отказал
       ▼                            ▼
    expired ───────────────► refund_pending ─────────────────► refunded
              оплата опоздала                  деньги вернулись
```

### Создание

```php
final class PlaceOrder
{
    /**
     * @param array<int, int> $items
     */
    public function handle(int $buyerId, string $idempotencyKey, array $items): int
    {
        ksort($items);

        return DB::transaction(function () use ($buyerId, $idempotencyKey, $items): int {
            $inserted = DB::table('orders')->insertOrIgnore([
                'buyer_id' => $buyerId,
                'idempotency_key' => $idempotencyKey,
                'status' => 'awaiting_payment',
                'amount' => 0,
                'deadline_at' => now()->addMinutes(15),
            ]);

            $orderId = (int) DB::table('orders')
                ->where('buyer_id', $buyerId)
                ->where('idempotency_key', $idempotencyKey)
                ->value('id');

            if ($inserted === 0) {
                return $orderId;
            }

            $amount = 0;

            foreach ($items as $offerId => $qty) {
                $reserved = DB::table('offers')
                    ->where('id', $offerId)
                    ->where('stock', '>=', $qty)
                    ->decrement('stock', $qty);

                if ($reserved === 0) {
                    throw new OutOfStock($offerId);
                }

                $amount += $qty * (int) DB::table('offers')->where('id', $offerId)->value('price');

                DB::table('reservations')->insert(['order_id' => $orderId, 'offer_id' => $offerId, 'qty' => $qty]);
            }

            DB::table('orders')->where('id', $orderId)->update(['amount' => $amount]);
            DB::table('outbox')->insert([
                'topic' => 'order.placed',
                'payload' => json_encode(['order_id' => $orderId], JSON_THROW_ON_ERROR),
            ]);

            return $orderId;
        });
    }
}
```

- Уникальный ключ на `(buyer_id, idempotency_key)` решает гонку двойного нажатия: второй запрос ждёт первый и получает
  тот же заказ. Повтор с другим составом корзины здесь не ловится, для этого хранят хеш запроса
  ([идемпотентность API](../../../web-development/api-design/idempotency/index.md)).
- `ksort` задаёт общий порядок блокировок. Без него две корзины с одинаковыми товарами в разном порядке дают
  взаимную блокировку.
- Не хватило одного товара — исключение откатывает весь заказ вместе с остальными резервами.
- Цена берётся из базы. Если она отличается от показанной, покупателю сообщают до оплаты.

### Оплата и отмена

```php
final class OrderSaga
{
    private const TRANSITIONS = [
        'awaiting_payment' => ['paid', 'expired'],
        'paid' => ['confirmed', 'refund_pending'],
        'expired' => ['refund_pending'],
        'refund_pending' => ['refunded'],
    ];

    public function onPaymentSucceeded(int $orderId, string $paymentId): void
    {
        DB::transaction(function () use ($orderId, $paymentId): void {
            if ($this->move($orderId, 'awaiting_payment', 'paid', ['payment_id' => $paymentId])) {
                $this->publish('order.paid', $orderId);

                return;
            }

            if ($this->move($orderId, 'expired', 'refund_pending', ['payment_id' => $paymentId])) {
                $this->publish('payment.refund_requested', $orderId);
            }
        });
    }

    public function expire(int $orderId): void
    {
        DB::transaction(function () use ($orderId): void {
            if (! $this->move($orderId, 'awaiting_payment', 'expired')) {
                return;
            }

            $items = DB::table('reservations')->where('order_id', $orderId)->orderBy('offer_id')->get();

            foreach ($items as $item) {
                DB::table('offers')->where('id', $item->offer_id)->increment('stock', $item->qty);
            }

            $this->publish('order.expired', $orderId);
        });
    }

    /**
     * @param array<string, mixed> $attributes
     */
    private function move(int $orderId, string $from, string $to, array $attributes = []): bool
    {
        if (! in_array($to, self::TRANSITIONS[$from] ?? [], true)) {
            throw new \LogicException("Transition {$from} -> {$to} is not allowed");
        }

        return DB::table('orders')
            ->where('id', $orderId)
            ->where('status', $from)
            ->update(['status' => $to, ...$attributes]) === 1;
    }

    private function publish(string $topic, int $orderId): void
    {
        DB::table('outbox')->insert([
            'topic' => $topic,
            'payload' => json_encode(['order_id' => $orderId], JSON_THROW_ON_ERROR),
        ]);
    }
}
```

Переход — это `UPDATE … WHERE status = 'из'`. Кто первым перевёл строку, тот и выполняет последствия, поэтому:

- повторный вебхук ничего не делает;
- отмена по сроку и оплата в одну секунду не пройдут обе;
- **опоздавшая оплата** попадает в `refund_pending`. Этот случай забывают чаще всего: деньги списаны, заказ отменён,
  и никто не знает.

Просроченные заказы выбирает планировщик с `FOR UPDATE SKIP LOCKED`, чтобы несколько экземпляров не мешали друг другу.

## Схема

```text
Браузер ─► API ─► PostgreSQL (orders, reservations, offers, outbox)
                      │
                  публикатор ─► RabbitMQ ─┬─► платежи ─► провайдер
                                          ├─► уведомления
                                          └─► индексация поиска
Провайдер ─► вебхук ─► API
Планировщик ─► отмена по сроку, сверка
```

## Отказы

| Что случилось | Что происходит |
|---|---|
| Таймаут при создании платежа | Повтор с тем же ключом идемпотентности у провайдера |
| Вебхук не пришёл | Сверка: заказы без ответа дольше 5 минут опрашивают у провайдера |
| Вебхук пришёл дважды или раньше ответа API | Переход по статусу, повтор безвреден |
| Возврат не прошёл | Повторы, затем ручной разбор; статус `refund_pending` виден на дашборде |
| Брокер недоступен | События копятся в outbox, заказ создаётся |
| База недоступна | Оформление недоступно; каталог работает из кэша и поиска |

Сверка с реестром провайдера раз в сутки обязательна: она находит то, что пропустили все остальные механизмы.

## Горячий товар

Резерв по одной строке в тесте — 1360 в секунду против 8300 по разным. Для обычной распродажи этого хватает. Если нет:

1. Сократить транзакцию: всё, что можно, сделать до `UPDATE` остатка.
2. Ограничить вход очередью ожидания: пускать не больше, чем есть товара с запасом.
3. Разбить остаток на несколько строк-долей. Цена — «есть 3 штуки, но в разных долях».

Списывать остаток в Redis — последний вариант: появляется второй источник истины и сверка между ними.

## Наблюдаемость

- Число заказов в каждом статусе и возраст самого старого. Растущий `refund_pending` — это чужие деньги.
- Доля отказов «нет в наличии» и доля отмен по сроку.
- Отставание outbox.
- Расхождение суточной сверки: норма — ноль.

## На 10×

Десять заказов в секунду не меняют ничего. Первым упрётся провайдер, затем горячие строки. Выделять заказы в
отдельный сервис заставляет не нагрузка, а команда; тогда резерв станет вызовом
[TCC](../../../distributed-systems/distributed-transactions/saga-pattern/index.md#tcc-и-резервирование).

## См. также

- [Webhook Security](../../../web-development/webhooks/security/index.md).
- [Idempotent Consumer](../../../distributed-systems/distributed-transactions/idempotent-consumer/index.md).
