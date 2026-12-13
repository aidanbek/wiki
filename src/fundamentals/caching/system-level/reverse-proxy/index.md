# Кэш на reverse proxy

Reverse proxy стоит перед приложением и может отдавать сохранённые ответы, не доходя до PHP. Это общий кэш в
терминах [HTTP-кэширования](../http-caching/index.md): он подчиняется заголовкам ответа, а сверх них —
собственной конфигурации. В цепочке он расположен за CDN, если тот есть, и перед PHP-FPM или Octane. Попадание
обходится в чтение файла или памяти, промах — в полный запрос к приложению.

Сверено с документацией nginx (модули `ngx_http_proxy_module`, `ngx_http_fastcgi_module`,
`ngx_http_upstream_module`), руководством Varnish по purge и ban и списком middleware Traefik Proxy (декабрь
2026). Конфигурации на странице не запускались.

## Что умеет какой прокси

| Прокси | HTTP-кэш | Сброс по событию |
|---|---|---|
| nginx | `proxy_cache`, `fastcgi_cache`; файлы на диске, ключи в разделяемой памяти | `proxy_cache_purge` только в коммерческой версии |
| Varnish | кэш в памяти, логика на VCL | `purge`, `ban`, модуль `xkey` |
| Traefik Proxy | среди встроенных middleware кэша нет | — |
| HAProxy | небольшой кэш в памяти (по памяти, без проверки по документации) | — |

Если на входе Traefik, кэшировать ответы приходится уровнем ниже (nginx перед PHP-FPM) или выше (CDN).

## nginx: proxy_cache

```nginx
proxy_cache_path /var/cache/nginx/api levels=1:2 keys_zone=api:50m max_size=5g inactive=60m use_temp_path=off;

map $http_authorization$cookie_session $skip_cache {
    default 1;
    ""      0;
}

server {
    location /api/catalog/ {
        proxy_pass http://app;

        proxy_cache api;
        proxy_cache_key "$scheme$host$request_uri";
        proxy_cache_valid 200 301 5m;
        proxy_cache_valid 404 30s;

        proxy_cache_bypass $skip_cache;
        proxy_no_cache $skip_cache;

        proxy_cache_lock on;
        proxy_cache_lock_timeout 5s;
        proxy_cache_lock_age 5s;

        proxy_cache_use_stale error timeout updating http_500 http_502 http_503 http_504;
        proxy_cache_background_update on;
        proxy_cache_revalidate on;

        add_header X-Cache-Status $upstream_cache_status always;
    }
}
```

### Хранилище: proxy_cache_path

| Параметр | Значение |
|---|---|
| `keys_zone=name:size` | разделяемая память под ключи и метаданные; 1 МБ вмещает около 8 тысяч ключей |
| `levels=1:2` | вложенность каталогов, чтобы не держать все файлы в одном |
| `max_size` | предел на диске; при превышении cache manager удаляет давно не использовавшиеся элементы |
| `min_free` | минимум свободного места на файловой системе (с 1.19.1) |
| `inactive` | элемент, к которому не обращались это время, удаляется независимо от свежести; по умолчанию 10 минут |
| `use_temp_path=off` | временные файлы пишутся сразу в каталог кэша, без копирования между файловыми системами |

`inactive` и срок свежести — разные вещи: первое решает, когда файл удаляется с диска, второе — когда ответ
считается устаревшим. Чтобы `proxy_cache_use_stale` было что отдавать, `inactive` должен быть больше срока
свежести. После старта nginx cache loader читает метаданные с диска порциями; кэш переживает рестарт, но в
контейнере без тома — нет.

### Срок: proxy_cache_valid и заголовки ответа

Приоритет источников срока:

1. `X-Accel-Expires` — секунды, `0` запрещает кэширование, `@время` задаёт абсолютный момент;
2. `Expires` или `Cache-Control` ответа;
3. `proxy_cache_valid` — для ответов без этих заголовков.

- `proxy_cache_valid 5m;` без кодов относится только к `200`, `301`, `302`; `any` — к любому коду.
- Ответ с `Set-Cookie` не кэшируется. Ответ с `Vary: *` не кэшируется; с другим `Vary` — кэшируется с учётом
  перечисленных заголовков запроса.
- `proxy_ignore_headers` отключает учёт `Cache-Control`, `Expires`, `Set-Cookie`, `Vary`, `X-Accel-Expires`.
- `proxy_cache_methods` по умолчанию `GET HEAD`; `proxy_cache_min_uses` позволяет кэшировать только то, что
  запросили несколько раз.

`X-Accel-Expires` даёт приложению отдельное управление сроком на nginx, не затрагивая `Cache-Control`, который
уйдёт в браузер. Как nginx разбирает отдельные директивы `Cache-Control` (`private`, `no-store`, `s-maxage`),
в документации не расписано; по памяти — `private`, `no-cache`, `no-store` запрещают кэширование, `s-maxage`
имеет приоритет над `max-age`.

### Ключ

По умолчанию `proxy_cache_key $scheme$proxy_host$request_uri`. `$proxy_host` — имя из `proxy_pass`, а не
заголовок `Host`: на многодоменной конфигурации в ключ ставят `$host`. У `fastcgi_cache_key` значения по
умолчанию нет, его задают всегда.

- `$request_uri` включает строку запроса как есть: `?a=1&b=2` и `?b=2&a=1`, а также любые `utm_*` — разные
  ключи. Метки рекламных систем вырезают на CDN или через `map` до формирования ключа.
- Всё, от чего зависит ответ, должно быть в ключе или в `Vary`: язык, валюта, регион, признак мобильной версии.
  Не попавший в ключ параметр означает, что одному пользователю отдадут ответ, собранный для другого.
- Чем больше в ключе, тем ниже hit ratio. Значение cookie целиком в ключе — по записи на пользователя.

### Обход по cookie и авторизации

`proxy_cache_bypass` запрещает брать ответ из кэша, `proxy_no_cache` — сохранять; обе срабатывают, если хотя бы
один аргумент непуст и не равен `0`. Их ставят парой: с одним только `bypass` личный ответ авторизованного
пользователя сохранится и уйдёт анонимному.

В примере `map` даёт `1`, когда есть `Authorization` или cookie `session`. С Laravel здесь есть ловушка:
маршруты группы `web` выдают cookie сессии каждому посетителю, включая анонимных, так что после первого визита
кэш обходят все. Варианты:

- кэшируемые адреса обслуживают маршруты без сессии (группа `api` или своя), и ответ не содержит `Set-Cookie`;
- обход включают по отдельной cookie, которую выставляют только при входе (`logged_in=1`).

`proxy_ignore_headers Set-Cookie` заставляет nginx сохранить ответ вместе с чужой cookie сессии и раздать её
всем. Если директива всё же нужна, вместе с ней ставят `proxy_hide_header Set-Cookie`.

### Один запрос к приложению вместо сотни

| Ситуация | Директива | Поведение |
|---|---|---|
| элемента в кэше нет | `proxy_cache_lock on` | один запрос идёт в приложение, остальные ждут появления ответа |
| ожидание дольше `proxy_cache_lock_timeout` (5 с) | — | ждавший запрос уходит в приложение, его ответ не кэшируется |
| первый запрос не завершился за `proxy_cache_lock_age` (5 с) | — | в приложение пропускается ещё один запрос |
| элемент устарел, идёт обновление | `proxy_cache_use_stale updating` | остальные получают устаревший ответ |
| то же, но без ожидания у первого запроса | `proxy_cache_background_update on` | устаревший ответ получают все, обновление идёт фоновым подзапросом |
| приложение отвечает ошибкой или недоступно | `proxy_cache_use_stale error timeout http_500 http_502 http_503 http_504` | отдаётся устаревший ответ |

`proxy_cache_lock` действует только при заполнении нового элемента; истечение закрывает `updating`. Вместе они
дают на уровне HTTP то же, что блокировка и SWR в приложении
(см. [cache stampede](../../cache-stampede/index.md)). `stale-while-revalidate` и `stale-if-error` из
`Cache-Control` ответа nginx понимает с 1.11.10; параметры директивы имеют над ними приоритет.

`proxy_cache_revalidate on` обновляет устаревший элемент условным запросом с `If-Modified-Since` и
`If-None-Match`: приложение может ответить `304`, не передавая тело.

### Состояние кэша

`$upstream_cache_status` принимает значения `MISS`, `BYPASS`, `EXPIRED`, `STALE`, `UPDATING`, `REVALIDATED`,
`HIT`. Его пишут в лог доступа и считают hit ratio по адресам; высокая доля `BYPASS` обычно означает cookie,
высокая доля `MISS` при повторяющихся адресах — параметры в ключе.

## nginx: fastcgi_cache

Когда nginx и PHP-FPM стоят в одном поде, вместо `proxy_cache_*` используют одноимённые `fastcgi_cache_*`.

```nginx
fastcgi_cache_path /var/cache/nginx/fcgi levels=1:2 keys_zone=fcgi:50m max_size=2g inactive=30m use_temp_path=off;

location ~ \.php$ {
    include fastcgi_params;
    fastcgi_pass unix:/run/php-fpm.sock;

    fastcgi_cache fcgi;
    fastcgi_cache_key "$scheme$request_method$host$request_uri";
    fastcgi_cache_valid 200 1m;
    fastcgi_cache_bypass $skip_cache;
    fastcgi_no_cache $skip_cache;
    fastcgi_cache_lock on;
    fastcgi_cache_use_stale error timeout updating http_500 http_503;
    fastcgi_cache_background_update on;
}
```

В Kubernetes у каждого пода свой каталог кэша: hit ratio делится на число подов, сброса по событию нет, после
выкладки кэш пуст. Такой кэш годится как микрокэш с TTL в секунды на анонимном трафике; всё, что требует сброса,
держат в Redis или на CDN.

## Микрокэш

Срок в 1–5 секунд на анонимных GET-запросах. Устарелость незаметна, инвалидация не нужна, а при 500 запросах в
секунду к одному адресу до приложения доходит один запрос в секунду. В сочетании с `proxy_cache_lock` и
`use_stale updating` это самая дешёвая защита страниц с резкими всплесками трафика (главная, акция).

## Varnish

Кэш в памяти с конфигурацией на VCL: решение о кэшировании, ключ и срок описываются кодом в `vcl_recv`,
`vcl_hash`, `vcl_backend_response`. Встроенная VCL не кэширует запросы с `Cookie` и `Authorization` и ответы с
`Set-Cookie` (по памяти), поэтому первая задача при внедрении — срезать ненужные cookie для анонимных
страниц.

Точечный сброс — запросом с методом `PURGE`, доступ ограничивают списком адресов:

```vcl
acl purge {
    "localhost";
    "10.0.0.0"/8;
}

sub vcl_recv {
    if (req.method == "PURGE") {
        if (!client.ip ~ purge) {
            return (synth(405, "Not allowed."));
        }
        return (purge);
    }
}
```

`purge` удаляет объект вместе со всеми вариантами по `Vary`. Групповой сброс по условию —
[ban](../../concepts/invalidation/ban/index.md); сброс по меткам — модуль `xkey` (см.
[surrogate keys](../../keys-and-tags/index.md)). У устаревших объектов есть grace-период — аналог
`stale-while-revalidate`.

## Purge в nginx без коммерческой версии

`proxy_cache_purge` в открытой версии отсутствует. Что делают вместо него:

- короткий срок и `use_stale updating` — сброс не нужен;
- версия в URL или в ключе (см. [версии ключей](../../keys-and-tags/index.md));
- принудительное обновление: запрос с заголовком, включённым в `proxy_cache_bypass`, минует кэш, а его ответ
  сохраняется поверх старого. Заголовок принимают только из внутренней сети;
- сторонний модуль `ngx_cache_purge` — требует сборки nginx с ним.

## Сценарии отказа

| Симптом | Причина |
|---|---|
| пользователь видит чужое имя или корзину | личный ответ сохранён: нет `proxy_no_cache`, игнорируется `Set-Cookie`, параметр не попал в ключ |
| hit ratio около нуля | cookie сессии у всех посетителей, метки в строке запроса, `Vary: Cookie` |
| после падения приложения все получают `502` | нет `proxy_cache_use_stale` или `inactive` меньше срока свежести |
| закэширована страница ошибки | `proxy_cache_valid any` или приложение отдало `200` с текстом ошибки |
| всплеск запросов к приложению после рестарта прокси | пустой кэш без `proxy_cache_lock` |
| диск заполнен | `max_size` больше тома или не задан |

## Чек-лист

- Для каждого кэшируемого адреса известно, от чего зависит ответ, и всё это есть в ключе или в `Vary`.
- `bypass` и `no_cache` стоят парой; авторизованные запросы не читают и не пишут кэш.
- Ошибкам задан отдельный короткий срок либо они не кэшируются.
- Включены `proxy_cache_lock` и `use_stale updating`; `inactive` больше срока свежести.
- `$upstream_cache_status` пишется в лог, hit ratio считается по адресам.
- Есть ответ на вопрос «как сбросить этот ответ раньше срока» — или срок достаточно короткий.

## См. также

- [HTTP-кэширование](../http-caching/index.md) — заголовки, которым подчиняется прокси.
- [CDN](../cdn/index.md) — следующий уровень снаружи.
- [Cache stampede](../../cache-stampede/index.md) — блокировка и SWR на уровне приложения.
- [Purge](../../concepts/invalidation/purge/index.md), [ban](../../concepts/invalidation/ban/index.md).
- [nginx](../../../../infrastructure/web-servers/nginx/index.md),
  [Traefik](../../../../infrastructure/web-servers/traefik/index.md).

## Источники

- [nginx: ngx_http_proxy_module](https://nginx.org/en/docs/http/ngx_http_proxy_module.html)
- [nginx: ngx_http_fastcgi_module](https://nginx.org/en/docs/http/ngx_http_fastcgi_module.html)
- [nginx: $upstream_cache_status](https://nginx.org/en/docs/http/ngx_http_upstream_module.html#var_upstream_cache_status)
- [Varnish: Purging and banning](https://www.varnish.org/docs/users-guide/purging/)
- [Traefik Proxy: HTTP Middlewares](https://doc.traefik.io/traefik/reference/routing-configuration/http/middlewares/overview/)
