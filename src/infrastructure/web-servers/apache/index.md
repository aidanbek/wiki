# Apache HTTP Server

В новом PHP-проекте с контейнерами Apache не нужен: его место занимают nginx или FrankenPHP. Страница — для старых систем,
которые приходится поддерживать или переносить.

## .htaccess

Файл с настройками прямо в каталоге. Удобен на общем хостинге и дорог везде, где есть доступ к основному конфигу.

- Сервер ищет `.htaccess` в каждом каталоге пути **на каждый запрос**, даже если файлов нет.
- Любой, кто может записать файл в каталог, меняет поведение сервера.

Поэтому правила переносят в основной конфиг, а поиск выключают:

```apache
<VirtualHost *:80>
    DocumentRoot /app/public

    <Directory /app/public>
        AllowOverride None
        Require all granted
        FallbackResource /index.php
    </Directory>

    <FilesMatch "^\.|\.php$">
        Require all denied
    </FilesMatch>

    <FilesMatch "^index\.php$">
        Require all granted
        SetHandler "proxy:fcgi://127.0.0.1:9000"
    </FilesMatch>
</VirtualHost>
```

Выполняется только `index.php`. Привычное `<FilesMatch "\.php$">` запустило бы и загруженный `evil.php`, а `.env` без
запрета отдаётся как обычный файл: в опыте произошло и то и другое.

Приложение после этого перестаёт читать свой `public/.htaccess`. В нём у Laravel не только маршрутизация, но и передача
заголовка `Authorization`: проверьте вход по токену.

## mod_php или PHP-FPM

| | `mod_php` | `proxy_fcgi` + PHP-FPM |
|---|---|---|
| Где PHP | внутри каждого процесса Apache | отдельный пул |
| Статика | занимает процесс с загруженным PHP | не трогает PHP |
| Модель процессов | только `prefork` | `event` |
| Свой пул и пользователь на сайт | нет | да |

`mod_php` с `prefork` — главная причина, по которой Apache считают прожорливым.

## Переезд на nginx

1. Выписать все `.htaccess`: редиректы, запреты, заголовки.
2. Перенести в `server` и `location`. Правила `RewriteRule` не переводят построчно, а пишут заново.
3. Сравнить ответы старого и нового сервера на списке реальных URL из лога: код, `Location`, заголовки.

## Проверка примеров

Конфиг запущен на Apache 2.4.72 и PHP-FPM 8.5. Поведение `.htaccess` сверено с документацией, остальное — по памяти.

## См. также

- [Nginx](../nginx/index.md), [PHP Runtime](../../../languages/php/runtime/index.md).

## Источники

- [Apache: .htaccess files](https://httpd.apache.org/docs/2.4/howto/htaccess.html)
