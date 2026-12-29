# Task Queues

Запрос кладёт задачу и сразу отвечает, воркер выполняет её отдельно.

## Что положить в задачу

- Идентификатор, а не объект: `order_id`, а не заказ целиком. Данные прочитают свежими.
- Всё, что должно остаться прежним: цену на момент заказа.
- Задача маленькая и повторяемая. «Разослать всем» разбивают на пачки.

## Задача и транзакция

Частая ошибка: задача ушла в Redis, а транзакция откатилась. Или воркер взял её раньше `COMMIT` и не нашёл заказ.

| Решение | Когда |
|---|---|
| Отправить после фиксации (`afterCommit()` в Laravel) | потеря редкой задачи терпима |
| Очередь в той же базе | теряться не должно, поток умеренный |
| [Outbox](../../../distributed-systems/distributed-transactions/outbox/index.md) | теряться не должно, брокер отдельный |

## Инструменты

| | Хранилище | Задача в транзакции | Для чего |
|---|---|---|---|
| [Laravel Queue](../../../languages/php/laravel/queues/index.md), драйвер `database` | PostgreSQL, MySQL | да, при том же соединении | небольшой поток |
| Laravel Queue с Horizon | Redis | нет | обычный выбор для PHP |
| River (Go) | PostgreSQL | да | сервис на Go с PostgreSQL |
| asynq (Go) | Redis | нет | Go, высокая скорость, терпимая потеря |
| RabbitMQ | свой брокер | нет | задачи между разными языками |

## Go: River

```go
type ReceiptArgs struct {
	OrderID int64 `json:"order_id"`
}

func (ReceiptArgs) Kind() string { return "receipt" }

type ReceiptWorker struct {
	river.WorkerDefaults[ReceiptArgs]
}

func (w *ReceiptWorker) Work(ctx context.Context, job *river.Job[ReceiptArgs]) error {
	return w.send(ctx, job.Args.OrderID)
}
```

```go
err := pgx.BeginFunc(ctx, pool, func(tx pgx.Tx) error {
	if err := saveOrder(ctx, tx, order); err != nil {
		return err
	}
	_, err := client.InsertTx(ctx, tx, ReceiptArgs{OrderID: order.ID}, nil)
	return err
})
```

В опыте транзакцию заказа 2 откатили: задача для него не появилась, выполнилась только задача заказа 1.

## Go: asynq

```go
task := asynq.NewTask("receipt", payload)
_, err := client.Enqueue(task, asynq.MaxRetry(5), asynq.Timeout(30*time.Second), asynq.Unique(time.Minute))
```

- Вторая такая же задача в течение минуты получила `task already exists`.
- Ошибка, обёрнутая в `asynq.SkipRetry`, не повторяется: задача сразу ушла в архив. Так отделяют «плохие данные» от
  «сервис недоступен».

Обе библиотеки ещё не выпустили версию 1.0: перед обновлением читают список изменений.

## Общие правила

- Срок выполнения есть у каждой задачи. Воркер видит `ctx.Done()` и останавливается.
- Срок, после которого брокер отдаст задачу другому, больше срока выполнения. Иначе она пойдёт дважды одновременно.
- Разные по длительности задачи — в разные очереди. Иначе письма ждут, пока соберётся отчёт.
- Следят за возрастом старейшей задачи, долей ошибок и длительностью.

## Проверка примеров

River 0.51.3 с PostgreSQL 17 и asynq 0.26.0 с Redis, Go 1.27: регистрация, откат, уникальность, архив. Фрагменты с
`saveOrder` и `send` сокращены.

## См. также

- [Паттерны](../patterns/index.md), [Background Jobs](../background-jobs/index.md),
  [выбор брокера](../../message-queues/index.md).

## Источники

- [River](https://riverqueue.com/docs), [asynq](https://github.com/hibiken/asynq)
