# systemd

Запускает сервисы на сервере, перезапускает упавшие и собирает их вывод. Нужен там, где нет Kubernetes: база, раннер GitLab,
воркер на отдельной машине.

## Воркер очереди

`/etc/systemd/system/shop-worker@.service`

```ini
[Unit]
Description=Shop queue worker %i
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=300
StartLimitBurst=10

[Service]
Type=exec
User=www-data
WorkingDirectory=/srv/shop/current
EnvironmentFile=/etc/shop/worker.env
ExecStart=/usr/bin/php artisan queue:work --sleep=1 --max-time=3600 --timeout=60
Restart=always
RestartSec=2
TimeoutStopSec=90
MemoryMax=512M
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ReadWritePaths=/srv/shop/shared/storage

[Install]
WantedBy=multi-user.target
```

```bash
systemd-analyze verify /etc/systemd/system/shop-worker@.service
systemctl daemon-reload
systemctl enable --now shop-worker@{1..4}
```

`@` делает из файла шаблон: четыре экземпляра, `%i` — номер.

## Restart

| Завершение | `on-failure` | `always` |
|---|---|---|
| Код 0 | нет | **да** |
| Код 1, сигнал, таймаут, OOM | да | да |
| `systemctl stop` | нет | нет |

Воркеру нужен `always`: по `--max-time` и `queue:restart` он выходит с кодом 0, и с `on-failure` очередь молча встанет.

**Предел запусков.** По умолчанию 5 за 10 секунд, потом systemd сдаётся:

```text
Scheduled restart job, restart counter is at 3.
Start request repeated too quickly.
Failed with result 'start-limit-hit'.
```

После этого сервис лежит, пока его не поднимут руками, даже если база уже вернулась. Предел и `RestartSec` подбирают так,
чтобы короткая недоступность базы в них уложилась. Ноль в `StartLimitIntervalSec` снимает предел. Возврат —
`systemctl reset-failed shop-worker@1`.

## Остановка

`stop` посылает SIGTERM и ждёт `TimeoutStopSec` (обычно 90 секунд), потом SIGKILL. В опыте процесс, не реагирующий на
SIGTERM, с `TimeoutStopSec=2` был убит через 2,2 секунды: `Failed with result 'timeout'`.

Значение должно быть больше самой долгой задачи, то есть больше `--timeout`.

## Type

| `Type` | Сервис считается запущенным |
|---|---|
| `simple` | сразу, даже если команды не существует |
| `exec` | когда программа запустилась |
| `notify` | когда программа сама сообщила о готовности (PostgreSQL, PHP-FPM) |
| `oneshot` | когда завершилась: скрипты и таймеры |

`After=postgresql.service` задаёт порядок, но не готовность базы. Приложение всё равно должно уметь подождать.

## Таймер вместо cron

`shop-backup.timer` запускает `shop-backup.service` с тем же именем:

```ini
[Timer]
OnCalendar=*-*-* 03:00:00
RandomizedDelaySec=10m
Persistent=true

[Install]
WantedBy=timers.target
```

- `Persistent=true` выполнит пропущенный запуск, если сервер был выключен.
- Второй экземпляр не стартует, пока работает первый. В cron для этого нужен `flock`.
- Вывод и код возврата остаются в журнале.

```bash
systemd-analyze calendar '*-*-* 03:00:00'
systemctl list-timers
```

Планировщику Laravel таймер с `OnCalendar=minutely` заменяет строку cron. Точность по умолчанию — минута, поэтому нужен
`AccuracySec=1s`.

## Диагностика

```bash
systemctl status shop-worker@1
journalctl -u 'shop-worker@*' --since '10 min ago' -f
journalctl -u shop-worker@1 -p err -b
systemctl show shop-worker@1 -p NRestarts -p Result
systemctl cat shop-worker@1
```

| `Result` | Причина |
|---|---|
| `exit-code` | программа вернула ошибку |
| `oom-kill` | превышен `MemoryMax` или кончилась память сервера |
| `timeout` | не остановилась или не запустилась вовремя |
| `start-limit-hit` | слишком частые падения |

`NRestarts` растёт, а статус зелёный — сервис падает и поднимается. Это повод для алерта.

Чужой unit не правят в `/usr/lib`: обновление пакета его затрёт. `systemctl edit nginx` создаёт дополнение. Чтобы заменить
`ExecStart`, сначала пишут пустой `ExecStart=`.

## Проверка примеров

systemd 261: `on-failure`, `always`, предел запусков, SIGKILL, OOM и календарь проверены временными сервисами пользователя.
Unit воркера прошёл `systemd-analyze verify`, но с Laravel не запускался. Остальное — документация и память.

## См. также

- [Supervisor](../supervisor/index.md), [воркеры Laravel](../../../languages/php/laravel/queues/index.md).
- [Деплой Laravel](../../deployment/laravel/index.md).

## Источники

- [systemd.service](https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html),
  [systemd.unit](https://www.freedesktop.org/software/systemd/man/latest/systemd.unit.html)
