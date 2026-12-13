# Laravel Queues

Очереди Laravel: задача сериализуется, кладётся в хранилище и выполняется долгоживущим воркером. Доставка —
at-least-once: задача может выполниться больше одного раза, и почти вся страница — про то, как с этим жить.
Сверено с документацией Laravel 13.x.

## Драйверы

| Драйвер | Когда брать | На что смотреть |
| --- | --- | --- |
| `database` | Небольшая нагрузка, нет желания заводить Redis; задачи в той же БД, что и данные | Таблица `jobs` растёт и конкурирует с рабочей нагрузкой БД |
| `redis` | Значение по умолчанию для прода; нужен для Horizon | `retry_after`, `block_for`; задачи живут в памяти Redis — нужна настроенная персистентность |
| `sqs` | Инфраструктура в AWS | Вместо `retry_after` — visibility timeout на стороне SQS |
| `beanstalkd` | Унаследованные системы | |
| `sync` | Тесты и локальная разработка: задача выполняется сразу в том же процессе | Поведение отличается от прода: исключение задачи прилетает в вызывающий код |
| `null` | Отбросить все задачи | |

Кроме них есть соединения `deferred` (выполнить после отправки HTTP-ответа в том же процессе), `background`
(в отдельном порождённом процессе) и `failover`. RabbitMQ и Kafka среди встроенных драйверов отсутствуют —
их подключают сторонними пакетами (см. [message queues](../../../../infrastructure/message-queues/index.md)).

Соединение и очередь — разные уровни: соединение — это хранилище, очередь — именованный список внутри него.
Приоритеты задаются порядком очередей у воркера: `--queue=high,default` сначала полностью выбирает `high`.

## Задача и её параметры

```php
namespace App\Jobs;

use App\Models\Order;
use App\Services\PaymentGateway;
use Illuminate\Contracts\Queue\ShouldQueue;
use Illuminate\Foundation\Queue\Queueable;
use Illuminate\Queue\Attributes\Backoff;
use Illuminate\Queue\Attributes\MaxExceptions;
use Illuminate\Queue\Attributes\Timeout;
use Illuminate\Queue\Attributes\Tries;
use Throwable;

#[Tries(5)]
#[MaxExceptions(3)]
#[Backoff([10, 60, 300])]
#[Timeout(30)]
final class CapturePayment implements ShouldQueue
{
    use Queueable;

    public function __construct(
        public readonly Order $order,
    ) {}

    public function handle(PaymentGateway $gateway): void
    {
        if ($this->order->refresh()->isPaid()) {
            return;
        }

        $gateway->capture($this->order->payment_id, idempotencyKey: "capture-{$this->order->id}");
        $this->order->markPaid();
    }

    public function failed(?Throwable $exception): void
    {
        $this->order->markPaymentFailed($exception?->getMessage());
    }
}
```

Атрибуты из `Illuminate\Queue\Attributes` — способ, описанный в документации 13.x; в существующем коде те же
параметры задаются свойствами (`public $tries = 5;`). Значение на задаче перекрывает флаг воркера. Модель в
конструкторе сериализуется как идентификатор и перечитывается из БД перед `handle()`; если строку успели
удалить, задача упадёт с `ModelNotFoundException` (атрибут `#[DeleteWhenMissingModels]` молча её отбрасывает).

## tries, backoff, timeout, retry_after

| Параметр | Где задаётся | По умолчанию | Смысл |
| --- | --- | --- | --- |
| `tries` | `#[Tries]`, метод `tries()`, `--tries` | 1 | Сколько попыток всего. `--tries=0` — бесконечно |
| `retryUntil()` / `#[RetryFor]` | Задача | — | Попытки до момента времени; имеет приоритет над `tries` |
| `maxExceptions` | `#[MaxExceptions]` | — | Сколько необработанных исключений допустимо, отдельно от числа попыток |
| `backoff` | `#[Backoff]`, метод `backoff()`, `--backoff` | 0 | Пауза перед повтором после исключения; массив — паузы по номерам попыток, последняя повторяется |
| `timeout` | `#[Timeout]`, `--timeout` | 60 с | Воркер, выполняющий задачу дольше, завершается с ошибкой. Требует расширения `pcntl` |
| `retry_after` | `config/queue.php`, на соединение | 90 с (redis) | Через сколько секунд задача, взятая и не завершённая, снова становится доступной |

Что считается попыткой — не только исключение. Попытку расходуют: необработанное исключение, ручной
`$this->release()`, middleware `WithoutOverlapping` или `RateLimited`, не получившее блокировку, таймаут и
обычное успешное выполнение. Поэтому задаче с rate limiting или `WithoutOverlapping` при `tries = 1` повтор не
достанется; для таких задач используют `retryUntil()` и ограничивают настоящие ошибки через `maxExceptions`.

Как параметры связаны:

- `timeout` < `retry_after`, с запасом в несколько секунд. `timeout` убивает зависший воркер, `retry_after`
  возвращает задачу в очередь. Если `retry_after` истечёт раньше, второй воркер возьмёт задачу, пока первый её
  ещё выполняет, — двойное выполнение.
- Самая долгая задача определяет `retry_after` всего соединения. Долгие задачи (импорт, отчёты) выносят в
  отдельное соединение с большим `retry_after`, чтобы не растягивать время восстановления коротких.
- Суммарное время повторов (`backoff`) должно перекрывать типичное время недоступности зависимости. Три
  попытки без паузы исчерпаются за секунду и не переживут даже короткий сбой.
- Таймаут задачи не отменяет блокирующий ввод-вывод: у HTTP-клиента и запросов к БД должны быть свои таймауты,
  меньшие таймаута задачи.
- При таймауте задача по умолчанию расходует попытку и возвращается в очередь; `#[FailOnTimeout]` сразу
  помечает её failed.
- Для SQS `retry_after` нет: повтор определяется visibility timeout очереди.

Исключения, при которых повторять бессмысленно (ошибка валидации, 4xx от внешнего API), завершают задачу сразу:
`$this->fail($exception)` внутри `handle()` или `dontRetry([...])` в `bootstrap/app.php`.

## Failed jobs

Задача, исчерпавшая попытки, записывается в таблицу `failed_jobs` (payload, исключение, время), у неё
вызывается метод `failed()`.

```shell
php artisan queue:failed
php artisan queue:retry ce7bb17c-cdd8-41f0-a8ec-7b4fef4e5ece
php artisan queue:retry --queue=payments
php artisan queue:retry all
php artisan queue:forget ce7bb17c-cdd8-41f0-a8ec-7b4fef4e5ece
php artisan queue:prune-failed --hours=168
```

- `failed_jobs` — это dead-letter queue приложения
  (см. [DLQ](../../../../infrastructure/async-processing/patterns/dead-letter-queue/index.md)): за её размером
  следят алертом, а не заглядывают по случаю.
- `queue:retry all` после сбоя зависимости безопасен только при идемпотентных задачах.
- `queue:prune-failed` по умолчанию удаляет записи старше 24 часов; его ставят в планировщик, иначе таблица
  растёт бесконечно.
- С Horizon для удаления используют `horizon:forget`.
- `queue:monitor redis:default --max=100` в планировщике раз в минуту порождает событие `QueueBusy`, когда
  очередь длиннее порога.

## Идемпотентные и уникальные задачи

Откуда берутся повторы: воркер убит после побочного эффекта, но до удаления задачи; `retry_after` истёк на
живой задаче; оператор сделал `queue:retry`; отправитель поставил задачу дважды. Защита — на стороне
обработчика (общий подход — в
[idempotency](../../../../infrastructure/async-processing/patterns/idempotency/index.md) и
[idempotent consumer](../../../../distributed-systems/distributed-transactions/idempotent-consumer/index.md)):

- Проверка состояния в начале: заказ уже оплачен — выходим (как в примере выше). Проверка и изменение должны
  быть атомарны: условный `UPDATE ... WHERE status = 'new'` или блокировка строки.
- Уникальный индекс в БД на естественный ключ операции — дубликат упирается в ограничение.
- Idempotency key во внешний API, детерминированный от данных задачи, а не случайный на каждую попытку.

Инструменты фреймворка решают соседние задачи и идемпотентность не заменяют:

| Инструмент | Что гарантирует | Чего не гарантирует |
| --- | --- | --- |
| `ShouldBeUnique` | Вторую задачу с тем же `uniqueId()` не поставят в очередь, пока первая не завершилась | Что задача не выполнится дважды при повторе |
| `ShouldBeUniqueUntilProcessing` | Блокировка снимается перед началом выполнения: изменения, пришедшие во время обработки, породят новую задачу | То же |
| `WithoutOverlapping` (middleware) | Две задачи с одним ключом не выполняются одновременно | Что вторая не выполнится после первой |
| `#[DebounceFor(30)]` | Из серии dispatch-ей в окне выполнится последний | |

```php
namespace App\Jobs;

use Illuminate\Contracts\Queue\ShouldBeUnique;
use Illuminate\Contracts\Queue\ShouldQueue;
use Illuminate\Foundation\Queue\Queueable;
use Illuminate\Queue\Attributes\UniqueFor;
use Illuminate\Queue\Middleware\WithoutOverlapping;

#[UniqueFor(3600)]
final class ReindexProduct implements ShouldQueue, ShouldBeUnique
{
    use Queueable;

    public function __construct(
        public readonly int $productId,
    ) {}

    public function uniqueId(): string
    {
        return (string) $this->productId;
    }

    public function middleware(): array
    {
        return [
            (new WithoutOverlapping("product:{$this->productId}"))->releaseAfter(10)->expireAfter(120),
        ];
    }

    public function handle(): void
    {
    }
}
```

Подводные камни уникальных задач:

- Блокировка лежит в кэше: драйвер должен поддерживать атомарные блокировки, а все серверы — смотреть в один
  кэш. Сброс кэша снимает все блокировки.
- `#[UniqueFor]` — страховка от вечной блокировки, если воркер умер и не освободил её. Значение меньше времени
  ожидания в очереди плюс выполнения — и уникальность нарушится.
- С `ShouldBeUnique` изменение, пришедшее во время обработки, теряется: новую задачу не поставят, а текущая
  уже прочитала старые данные. Для «переиндексируй актуальное состояние» нужен `ShouldBeUniqueUntilProcessing`.
- На задачи внутри batch уникальность не распространяется.
- `WithoutOverlapping` возвращает задачу в очередь и расходует попытку; `expireAfter` должен быть больше
  таймаута задачи.

## Batching и chains

```php
use App\Jobs\ImportCsvChunk;
use Illuminate\Bus\Batch;
use Illuminate\Support\Facades\Bus;

$batch = Bus::batch([
    new ImportCsvChunk($path, 1, 1000),
    new ImportCsvChunk($path, 1001, 2000),
])
    ->then(fn (Batch $batch) => logger()->info('Import finished', ['id' => $batch->id]))
    ->catch(fn (Batch $batch, Throwable $e) => logger()->error('Import failed', ['id' => $batch->id]))
    ->finally(fn (Batch $batch) => cache()->forget("import:{$batch->id}"))
    ->allowFailures()
    ->name('csv-import')
    ->dispatch();
```

- Batch — параллельное выполнение набора задач с общими колбэками и прогрессом; chain (`Bus::chain([...])`) —
  строго последовательное, с остановкой на первой упавшей задаче.
- Нужна таблица `job_batches` (`php artisan make:queue-batches-table`) и трейт `Illuminate\Bus\Batchable` на
  задачах; `queue:prune-batches` чистит её по расписанию.
- Без `allowFailures()` первая упавшая задача помечает batch отменённым; остальные задачи должны сами
  проверять `$this->batch()->cancelled()`.
- Колбэки сериализуются и выполняются позже в воркере: `$this` в них использовать нельзя.
- `queue:retry-batch <uuid>` повторяет упавшие задачи batch.

## Воркеры

```shell
php artisan queue:work redis --queue=high,default --tries=3 --backoff=10 --timeout=60 --sleep=3 --max-jobs=1000 --max-time=3600 --memory=256
```

Воркер загружает приложение один раз: изменения кода он не видит, статическое состояние между задачами не
сбрасывается. `--max-jobs`, `--max-time` и `--memory` (128 MB по умолчанию) завершают процесс между задачами,
процесс-менеджер запускает новый. `queue:listen` перезагружает приложение на каждую задачу — только для
разработки. Подробнее о модели процесса — в [Runtime](../../runtime/index.md).

### Horizon

Horizon — надстройка над Redis-очередями: конфигурация воркеров в коде (`config/horizon.php`), автобалансировка
числа процессов между очередями, дашборд с метриками, тегами и упавшими задачами. С другими драйверами не
работает.

```php
return [
    'environments' => [
        'production' => [
            'supervisor-default' => [
                'connection' => 'redis',
                'queue' => ['high', 'default'],
                'balance' => 'auto',
                'autoScalingStrategy' => 'time',
                'minProcesses' => 1,
                'maxProcesses' => 10,
                'balanceMaxShift' => 1,
                'balanceCooldown' => 3,
                'tries' => 3,
                'timeout' => 60,
                'memory' => 128,
                'maxJobs' => 1000,
                'maxTime' => 3600,
            ],
        ],
    ],
];
```

- `balance`: `auto` — процессы перераспределяются по нагрузке очередей (стратегии `time`, `size`, `log`);
  `simple` — поровну; `false` — строго по порядку очередей. При `auto` порядок очередей не задаёт приоритет.
- `timeout` супервизора должен быть больше таймаута любой задачи и на несколько секунд меньше `retry_after`:
  при уменьшении числа процессов Horizon принудительно завершает воркеры, работающие дольше.
- Тяжёлые задачи — в отдельный супервизор с малым `maxProcesses`, иначе автобалансировка отдаст им все ядра.
- `horizon:snapshot` в планировщике каждые пять минут — без него графики метрик пусты.

## Остановка воркеров при выкладке

Что происходит с сигналами: получив `SIGTERM`, `SIGQUIT` или `SIGINT`, воркер дорабатывает текущую задачу и
выходит. `queue:restart` делает то же без сигналов — пишет отметку в кэш, воркеры проверяют её между задачами
(поэтому нужен общий для всех серверов кэш). С Horizon — `horizon:terminate`. В Laravel 13 есть общая команда
`php artisan reload` для всех долгоживущих сервисов.

Supervisor:

```ini
[program:laravel-worker]
process_name=%(program_name)s_%(process_num)02d
command=php /var/www/app/artisan queue:work redis --sleep=3 --tries=3 --max-time=3600
autostart=true
autorestart=true
stopasgroup=true
killasgroup=true
numprocs=4
redirect_stderr=true
stdout_logfile=/var/log/worker.log
stopwaitsecs=90
```

Параметры Supervisor, от которых зависит остановка и перезапуск (значения по умолчанию — из документации
Supervisor 4):

| Параметр | По умолчанию | Что делает и что ставить воркеру |
| --- | --- | --- |
| `stopsignal` | `TERM` | Сигнал остановки. `queue:work` и Horizon корректно завершаются по `TERM`, менять не нужно. Другим программам нужен свой: PHP-FPM и nginx завершают запросы по `QUIT`, а по `TERM` обрывают их |
| `stopwaitsecs` | 10 | Сколько ждать выхода после `stopsignal`, прежде чем послать `KILL`. Больше самой долгой задачи |
| `stopasgroup` / `killasgroup` | `false` | Слать сигнал всей группе процессов. Нужно, если команда запущена через shell или задача порождает дочерние процессы; `stopasgroup=true` включает и `killasgroup` |
| `startsecs` | 1 | Сколько секунд процесс должен прожить, чтобы старт считался успешным (переход из `STARTING` в `RUNNING`). Выход раньше — неудачный старт, даже с кодом 0 |
| `startretries` | 3 | Число неудачных стартов подряд, после которого процесс получает состояние `FATAL` и Supervisor перестаёт его поднимать |
| `autorestart` | `unexpected` | `unexpected` перезапускает только при коде выхода не из `exitcodes` (по умолчанию `0`); `true` — всегда |

Два следствия для воркеров Laravel:

- `autorestart=true`, а не значение по умолчанию: воркер, завершившийся по `--max-time`, `--max-jobs` или
  `queue:restart`, выходит с кодом 0, и при `unexpected` Supervisor его не поднимет — пул воркеров молча
  уменьшается.
- Воркер, который падает сразу после запуска (нет соединения с Redis, ошибка в конфиге после выкладки), за три
  попытки уходит в `FATAL` и остаётся лежать, когда зависимость уже вернулась. `startsecs` оставляют небольшим,
  `startretries` увеличивают, а на состояние `FATAL` ставят алерт (`supervisorctl status`). По той же причине
  под Supervisor не запускают `queue:work --once` и `--stop-when-empty`: быстрый выход засчитывается как
  неудачный старт.

То же под systemd — шаблонный unit `laravel-worker@.service`, экземпляры `laravel-worker@1` … `@4`:

```ini
[Unit]
Description=Laravel queue worker %i
After=network-online.target

[Service]
User=www-data
WorkingDirectory=/var/www/app
ExecStart=/usr/bin/php artisan queue:work redis --sleep=3 --tries=3 --max-time=3600
Restart=always
RestartSec=2
KillSignal=SIGTERM
KillMode=mixed
TimeoutStopSec=90

[Install]
WantedBy=multi-user.target
```

- `TimeoutStopSec` — аналог `stopwaitsecs`: сколько ждать после `KillSignal`, прежде чем послать `SIGKILL`. Без
  явного значения берётся `DefaultTimeoutStopSec` менеджера (в стандартной сборке 90 секунд).
- `KillMode` определяет, кому идут сигналы. `control-group` (по умолчанию) шлёт `SIGTERM` сразу всем процессам
  cgroup юнита: дочерний процесс задачи (`ffmpeg`, `pg_dump`, `Process::run()`) погибнет одновременно с тем, как
  воркер начнёт дорабатывать задачу. `mixed` шлёт `SIGTERM` только главному процессу, а `SIGKILL` по истечении
  таймаута — всем оставшимся; для воркеров это правильный режим. `process` и `none` оставляют осиротевшие
  процессы, документация systemd их не рекомендует.
- `Restart=always`, а не `on-failure`, по той же причине, что `autorestart=true`: штатный выход с кодом 0
  `on-failure` не перезапускает.

Правила, из-за нарушения которых задачи обрываются посреди работы:

- Время ожидания перед принудительным убийством (`stopwaitsecs` в Supervisor, `terminationGracePeriodSeconds`
  в Kubernetes, см. [pod lifecycle](../../../../infrastructure/containerization/k8s/pod-lifecycle/index.md))
  должно быть больше самой долгой задачи. Иначе процесс получит `SIGKILL`, задача оборвётся и
  повторится после `retry_after`.
- `block_for = 0` у Redis-соединения блокирует воркер до появления задачи, и сигналы в это время не
  обрабатываются; ставят небольшое положительное значение (например, 5).
- В контейнере воркер должен получать сигнал напрямую: если `artisan` запущен через shell-обёртку без `exec`,
  `SIGTERM` достанется оболочке.
- Долгая задача может реагировать на сигнал сама: интерфейс `Illuminate\Contracts\Queue\Interruptible` и метод
  `interrupted(int $signal)` позволяют сохранить прогресс и выйти раньше.
- Новый код и старые задачи: payload в очереди сериализован старой версией класса. Переименование класса или
  изменение конструктора ломает уже поставленные задачи — такие изменения выкладывают в два шага.
- `queue:pause` и `queue:continue` приостанавливают выборку из очереди, не останавливая процессы, — на время
  работ с зависимостью.

## Планировщик: schedule:run

Планировщик Laravel — не демон: cron (или Kubernetes CronJob) раз в минуту запускает `php artisan schedule:run`,
команда сравнивает текущее время с расписанием из `routes/console.php` и запускает то, что пора. Отсюда три
вопроса, которые фреймворк сам не решает: что делать, если прошлый запуск ещё идёт, если `schedule:run`
выполняется на нескольких серверах и что такое «02:30» в день перевода часов.

```php
use Illuminate\Support\Facades\Cache;
use Illuminate\Support\Facades\Schedule;

Schedule::command('feeds:export')
    ->everyFiveMinutes()
    ->withoutOverlapping(30)
    ->onOneServer()
    ->runInBackground();

Schedule::command('reports:daily')
    ->dailyAt('03:15')
    ->timezone('Asia/Almaty')
    ->onOneServer();

Schedule::call(fn () => Cache::forget('rates'))
    ->name('rates:flush')
    ->hourly()
    ->onOneServer();
```

| Метод | От чего защищает | На чём основан | Срок блокировки |
| --- | --- | --- | --- |
| `withoutOverlapping($minutes)` | Новый запуск, пока предыдущий не закончился | Блокировка в кэше приложения, снимается по завершении задачи | 1440 минут (24 часа), если не задано иное |
| `onOneServer()` | Один и тот же запуск на нескольких серверах | Атомарная блокировка в кэше с ключом «имя задачи + время `Hi`»; выигрывает первый сервер | 3600 секунд |

- Это разные защиты, и обычно нужны обе: `onOneServer` не мешает задаче, стартовавшей в 10:00, пересечься с
  запуском в 10:05, а `withoutOverlapping` без общего кэша действует только в пределах одного сервера.
- `onOneServer` требует, чтобы кэш по умолчанию был `database`, `memcached`, `dynamodb` или `redis` и чтобы все
  серверы ходили в один и тот же экземпляр; хранилище для блокировок меняется через `Schedule::useCache()`.
  Замыканию обязательно нужно имя (`name()`), иначе оно выполнится на каждом сервере.
- Блокировка `withoutOverlapping` снимается при завершении задачи. Если процесс убит (`SIGKILL`, OOM, выселение
  пода), она остаётся до истечения срока, и задача молча пропускается — при значении по умолчанию до суток.
  Поэтому срок задают явно, немного больше максимальной длительности задачи; снять зависшие блокировки вручную —
  `php artisan schedule:clear-cache`.
- Ключ `onOneServer` содержит часы и минуты, поэтому часы серверов должны совпадать с точностью до минуты.
- Задачи одной минуты выполняются последовательно в порядке объявления: долгая задача задерживает остальные.
  `runInBackground()` (только для `command` и `exec`) запускает их параллельно.
- В Kubernetes `schedule:run` запускают одним CronJob с `concurrencyPolicy: Forbid` (см.
  [Workloads](../../../../infrastructure/containerization/k8s/workloads/index.md)): под один, и `onOneServer`
  нужен лишь как страховка. Кэш блокировок при этом обязан быть общим (Redis, БД): `file`-кэш живёт в файловой
  системе пода и исчезает вместе с ним. Тяжёлую работу из пода планировщика выносят в очередь
  (`Schedule::job(...)`), чтобы минутный под не жил дольше минуты.
- Реализация блокировок — та же `Cache::lock`, что описана в
  [распределённых блокировках на Redis](../../../../databases/nosql/key-value/redis/distributed-locks/index.md),
  со всеми её ограничениями: это защита от дублей, а не гарантия единственности.

Часовые пояса и перевод часов. По умолчанию время расписания — это `app.timezone`; `timezone()` задаёт пояс
задаче, `app.schedule_timezone` — всем задачам. Если пояс переводит часы, локальное время дважды в год ведёт
себя не так, как ждёт расписание:

- Весной час пропадает (в Европе 02:00–03:00 в ночь перевода): задача на 02:30 в этот день не запустится вовсе.
- Осенью час повторяется (01:00–02:00 или 02:00–03:00 в зависимости от пояса): задача на 02:30 запустится
  дважды, с интервалом в час.
- Интервальные задачи (`everyFiveMinutes`, `hourly`) перевод часов не ломает; страдают привязанные к времени
  суток.

Документация Laravel по этой причине советует не привязывать расписание к поясам с переводом часов. Практика:
`app.timezone = UTC` и расписание в UTC; если отчёт должен выходить «в девять утра по местному» в поясе с DST —
не ставить запуск на интервал с 01:00 до 03:00 местного времени и делать задачу идемпотентной (отчёт за дату, а
не «за последние 24 часа»), тогда повторный запуск безвреден, а пропущенный восстанавливается ручным запуском с
параметром даты. Пояс `Asia/Almaty` часы не переводит, для него проблема не возникает. Та же логика действует
для `timeZone` в Kubernetes CronJob и для системного cron.

После выкладки долгоживущий `schedule:run` (он живёт всю минуту, если есть задачи чаще раза в минуту)
прерывают командой `php artisan schedule:interrupt`; `schedule:list` показывает расписание и время следующего
запуска — им удобно проверять выражения после изменения.

## Диагностика

| Симптом | Вероятная причина |
| --- | --- |
| Задача выполняется дважды, без ошибок в логах | `retry_after` меньше реального времени выполнения или `timeout` ≥ `retry_after` |
| `MaxAttemptsExceededException`, хотя `handle()` не падал | Попытки израсходованы таймаутами, `release()` или middleware |
| Задачи выполняют старый код | Воркеры не перезапущены после выкладки |
| `ModelNotFoundException` сразу после dispatch | Dispatch внутри транзакции без `afterCommit` (см. [Eloquent](../eloquent/index.md)) |
| Память воркера растёт | Статические накопители, незакрытые ресурсы; ограничить `--max-jobs`/`--memory` и искать утечку |
| Очередь растёт при простаивающих воркерах | Воркеры слушают другую очередь или соединение; очередь на паузе |

## См. также

- [Task Queues](../../../../infrastructure/async-processing/task-queues/index.md) и
  [Retry Mechanisms](../../../../infrastructure/async-processing/patterns/retry-mechanisms/index.md).
- [Supervisor](../../../../infrastructure/process-management/supervisor/index.md) — процесс-менеджер для воркеров.
- [Octane](../octane/index.md) — те же правила про состояние в долгоживущем процессе.
- [PHP Testing](../../../../testing/php-testing/index.md) — `Queue::fake()` и тесты задач.
- [Redis в Laravel](../../../../databases/nosql/key-value/redis/laravel/index.md) — ключи очереди в Redis, память, политика вытеснения, Horizon и Cluster.

## Источники

- [Laravel 13.x: Queues](https://laravel.com/docs/13.x/queues)
- [Laravel 13.x: Horizon](https://laravel.com/docs/13.x/horizon)
- [Laravel 13.x: Deployment](https://laravel.com/docs/13.x/deployment)
- [Laravel 13.x: Task Scheduling](https://laravel.com/docs/13.x/scheduling) и
  [CacheSchedulingMutex](https://github.com/laravel/framework/blob/13.x/src/Illuminate/Console/Scheduling/CacheSchedulingMutex.php)
  — ключ и срок блокировки `onOneServer`.
- [Supervisor: Configuration File](https://supervisord.org/configuration.html) — параметры секции `[program:x]`.
- [systemd.kill](https://www.freedesktop.org/software/systemd/man/latest/systemd.kill.html) и
  [systemd.service](https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html) — `KillMode`,
  `KillSignal`, `TimeoutStopSec`, `Restart`.
- [laravel/framework 13.x: Queue\Worker](https://github.com/laravel/framework/blob/13.x/src/Illuminate/Queue/Worker.php)
  — обработка сигналов и условия остановки.
