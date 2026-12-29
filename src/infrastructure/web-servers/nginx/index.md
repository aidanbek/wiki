# Nginx

Веб-сервер и reverse proxy. Один рабочий процесс обслуживает тысячи соединений в цикле событий, поэтому медленный клиент
не занимает воркер PHP. В стеке с PHP-FPM он отдаёт статику, буферизует ответы и говорит с FPM по FastCGI.

## Конфиг для Laravel

```nginx
server {
    listen 80;
    root /app/public;
    server_tokens off;
    client_max_body_size 10m;

    location / {
        try_files $uri /index.php?$query_string;
    }

    location = /index.php {
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME $realpath_root$fastcgi_script_name;
        fastcgi_pass 127.0.0.1:9000;
        fastcgi_connect_timeout 3s;
        fastcgi_read_timeout 35s;
    }

    location ~ \.php$ {
        return 404;
    }

    location ~ /\.(?!well-known/) {
        return 404;
    }
}
```

- Выполняется только `index.php`. Случайно загруженный `evil.php` не запустится.
- Блок `location ~ \.php$` обязателен. Без него `try_files` находит `evil.php` как обычный файл и отдаёт **исходный код**.
- `$realpath_root` раскрывает симлинк. При деплое сменой симлинка OPcache не перепутает старый и новый релиз.
- Точечные файлы (`.env`, `.git`) закрыты, `.well-known` оставлен.

Таймауты FPM и nginx согласуют друг с другом:
[PHP Runtime](../../../languages/php/runtime/index.md#Таймауты-php-fpm-и-nginx).

## Как выбирается location

Порядок в файле важен только для регулярных выражений.

1. Точное совпадение `=` — сразу победа.
2. Самый длинный префикс запоминается. Если у него `^~`, поиск закончен.
3. Регулярные выражения по порядку в файле, первое подошедшее побеждает.
4. Ни одно не подошло — берётся запомненный префикс.

| Запрос | Есть в конфиге | Сработало |
|---|---|---|
| `/img/a.png` | `/img/` и `~ \.png$` | `~ \.png$` |
| `/static/a.png` | `^~ /static/` и `~ \.png$` | `^~ /static/` |
| `/img/x.png` | `= /img/x.png` | точное |
| `/img/readme` | `/img/` | `/img/` |

## Слэш в proxy_pass

Запрос — `/api/users`:

| Директива в `location /api/` | Бэкенд получит |
|---|---|
| `proxy_pass http://app;` | `/api/users` |
| `proxy_pass http://app/;` | `/users` |

## Повтор на другом сервере

`proxy_next_upstream` по умолчанию — `error timeout`. Опыт: два бэкенда отвечают за 3 секунды, `proxy_read_timeout 1s`.

| Запрос | Попыток | Ответ клиенту |
|---|---|---|
| GET | 2 | 504 через 2 с |
| POST | 1 | 504 через 1 с |
| POST с `non_idempotent` | 2 | 504 через 2 с |

- Таймаут не отменяет работу: оба бэкенда выполнили запрос до конца. С `non_idempotent` заказ создастся дважды.
- Под перегрузкой повторы удваивают нагрузку. Ограничивают `proxy_next_upstream_tries` и `proxy_next_upstream_timeout`.

## Соединения с бэкендом

С версии 1.29.7 nginx по умолчанию говорит с HTTP-бэкендом по HTTP/1.1 и держит до 32 свободных соединений на процесс.
В более старых соединение открывается на каждый запрос, пока не настроить это вручную:

```nginx
upstream app {
    server app-1:8080;
    server app-2:8080;
    keepalive 32;
}

server {
    location / {
        proxy_pass http://app;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
    }
}
```

Версию проверяют командой `nginx -v`. Время жизни свободного соединения у бэкенда должно быть **больше**, чем у nginx,
иначе запрос попадёт в закрываемое соединение и вернётся 502.

## Лог, по которому видно виновника

```nginx
log_format timing '$request_method $uri $status rt=$request_time ut=$upstream_response_time '
                  'us=$upstream_status ua=$upstream_addr';
```

Строки из опыта:

```text
GET /index.php 504 rt=1.001 ut=1.001 us=504 ua=172.22.0.2:9000
GET /dead 502 rt=0.000 ut=0.001 us=502 ua=127.0.0.1:9
GET /index.php 499 rt=0.502 ut=0.501 us=- ua=172.22.0.2:9000
GET /retry 504 rt=2.003 ut=1.002, 1.002 us=504, 504 ua=172.22.0.3:80, 172.22.0.4:80
```

| Код | Что случилось | Где искать |
|---|---|---|
| 499 | клиент ушёл, не дождавшись | медленный ответ или короткий таймаут выше |
| 502 | бэкенд отказал или оборвал соединение | FPM не запущен, воркер убит |
| 504 | бэкенд не ответил вовремя | медленный запрос, очередь к FPM |
| 413 | тело больше `client_max_body_size` (1 МБ по умолчанию) | загрузка файлов |
| 429 или 503 | сработал `limit_req` | [rate limiting](../../resilience/rate-limiting/index.md) |

`rt` намного больше `ut` — медленный клиент, приложение ни при чём.

`limit_req` не действует в `location` с `return`: ответ уходит раньше проверки. В опыте 8 запросов из 8 прошли, а с
`try_files` прошли 4.

## Применение конфига

```bash
nginx -t && nginx -s reload
nginx -T | less
```

- `reload` запускает новые процессы, старые доделывают свои запросы. В опыте 40 запросов при четырёх reload прошли без ошибок.
- С ошибкой в конфиге `reload` не применяется, работает прежний. Опасен рестарт: с таким конфигом nginx не поднимется.
- `nginx -T` печатает итоговый конфиг со всеми `include`.
- Долгие соединения (WebSocket) держат старые процессы. Предел — `worker_shutdown_timeout`.

## Числа

- `worker_processes auto` — по числу ядер **узла**. В контейнере с лимитом 1 CPU на 32 ядрах будет 32 процесса, поэтому
  там число задают явно.
- `worker_connections` — по умолчанию 512 на процесс. Проксируемый запрос занимает два: к клиенту и к бэкенду.

## Проверка примеров

nginx 1.29.8 и PHP-FPM 8.5: `location`, слэш, повторы, коды, лимит и reload запущены. Блок с `keepalive` запущен, но повторное использование соединений не измерялось;
разница версий — из документации. Число процессов в контейнере и `worker_shutdown_timeout` — по памяти.

## См. также

- [Путь запроса](../request-path/index.md) — WAF, Traefik, nginx, PHP-FPM вместе.
- [Traefik](../traefik/index.md) — таблица отличий.

## Источники

- [nginx: proxy module](https://nginx.org/en/docs/http/ngx_http_proxy_module.html),
  [upstream](https://nginx.org/en/docs/http/ngx_http_upstream_module.html),
  [core](https://nginx.org/en/docs/http/ngx_http_core_module.html), [сигналы](https://nginx.org/en/docs/control.html)
