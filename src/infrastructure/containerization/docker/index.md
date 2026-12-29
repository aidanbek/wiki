# Docker

Контейнер — обычный процесс Linux, которому ядро показывает отдельную систему. Образ — набор слоёв с файлами.

| Механизм | Что даёт |
|---|---|
| namespaces | своё: процессы (`pid`), сеть (`net`), файловая система (`mnt`), имя хоста (`uts`), IPC, пользователи (`user`) |
| cgroups v2 | пределы CPU и памяти, учёт расхода |
| OverlayFS | слои образа только для чтения и тонкий слой записи сверху |

Ядро общее с хостом. Отсюда скорость и отсюда же слабость изоляции по сравнению с виртуальной машиной. `user` namespace по
умолчанию не включён: root в контейнере — root и на хосте, если выберется.

## Образ для Laravel

```dockerfile
# syntax=docker/dockerfile:1
FROM composer:2 AS vendor
WORKDIR /app
COPY composer.json composer.lock ./
RUN --mount=type=cache,target=/tmp/cache \
    composer install --no-dev --no-scripts --no-autoloader --prefer-dist --no-interaction --ignore-platform-reqs
COPY . .
RUN composer dump-autoload --no-dev --no-scripts --classmap-authoritative

FROM php:8.5-fpm-alpine AS app
RUN apk add --no-cache libpq \
    && apk add --no-cache --virtual .build libpq-dev \
    && docker-php-ext-install pdo_pgsql pcntl \
    && apk del .build
WORKDIR /app
COPY --from=vendor /app /app
RUN chown -R www-data:www-data storage bootstrap/cache
USER www-data
CMD ["php-fpm"]
```

`.dockerignore`:

```text
.git
.env*
*.log
vendor
node_modules
tests
storage/logs
```

Один и тот же проект, собранный «в лоб» (`COPY . .`, `composer install` в `php:8.4-cli`) и в две стадии:

| | В лоб | Две стадии |
|---|---|---|
| Размер | 654 МБ | 92 МБ |
| `.env` в образе | **есть** | нет |
| Пакеты для разработки | есть | нет |
| Пользователь | root | www-data |
| После правки одного файла | заново `apt-get` и `composer install`, 11 с | установка пакетов из кэша, около секунды |

## Почему так

- **Порядок слоёв.** Изменился слой — пересобираются все ниже. `composer.lock` меняется редко, код — всегда, поэтому сначала
  зависимости, потом код.
- **Кэш-монтирование** хранит скачанные пакеты между сборками и не попадает в образ. В CI живёт только на том же раннере,
  если не настроен внешний кэш (`--cache-to`).
- **Удалённый файл остаётся** в нижнем слое. Секрет, скопированный и удалённый следующей командой, можно достать. Для
  приватных пакетов — `RUN --mount=type=secret`.
- **`--ignore-platform-reqs`** нужен, потому что в образе `composer` нет ваших расширений. Недостающее тогда обнаружится
  только при запуске, поэтому в CI на готовом образе выполняют `composer check-platform-reqs`.
- **`--no-scripts`** откладывает `package:discover` Laravel. Его запускают в финальном образе: `php artisan package:discover`.
- **Код принадлежит root**, писать можно только в `storage` и `bootstrap/cache`. Взломанный процесс не подменит `index.php`.

Образ Go на `distroless` — в [Go: сборка](../../../languages/go/modules-and-tooling/index.md#Минимальный-многостадийный-dockerfile).

## Alpine или Debian

| | Alpine | Debian slim |
|---|---|---|
| Размер | меньше | больше |
| libc | musl | glibc |
| Готовые бинарные пакеты | подходят не все | подходят |
| Отличия поведения | DNS, `iconv`, локали | как на обычном сервере |

Нет причины экономить десятки мегабайт — берите Debian. Базовый слой общий и скачивается на узел один раз.

## Теги

- `latest` — просто имя. Сегодня и завтра это разные образы, откатиться некуда.
- Свои образы помечают хешем коммита. Один образ проходит все окружения, настройки приходят снаружи.
- Базовый образ закрепляют до минорной версии или дайджеста (`@sha256:...`) и обновляют ботом. Без обновлений закреплённый
  образ копит уязвимости: [сканирование](../../../security/vulnerability-management/index.md).

## Запуск

- `CMD` в форме массива: `CMD ["php-fpm"]`. Строка запускает оболочку, и сигнал остановки до процесса не доходит:
  [PID 1](../k8s/pod-lifecycle/index.md).
- Один процесс — один контейнер. Воркер очереди и планировщик — тот же образ с другой командой.
- Лог — в stdout и stderr.
- Данные — в томах. Слой записи исчезает вместе с контейнером.
- `HEALTHCHECK` понимают Docker и Compose. Kubernetes его игнорирует, там свои пробы.

## Локальная среда: Compose

```yaml
services:
  app:
    build: .
    environment:
      DB_HOST: db
      DB_PASSWORD: local
    volumes:
      - .:/app
    depends_on:
      db:
        condition: service_healthy

  db:
    image: postgres:17
    environment:
      POSTGRES_PASSWORD: local
    ports:
      - "127.0.0.1:5432:5432"
    volumes:
      - db:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U postgres"]
      interval: 2s
      retries: 15

volumes:
  db:
```

- `depends_on` без `condition` ждёт запуска контейнера, а не готовности базы.
- Порт публикуют на `127.0.0.1`: иначе база видна всей сети.
- Монтирование `.:/app` закрывает `vendor` из образа тем, что лежит на диске.
- `docker compose down -v` удаляет и данные.

## Место на диске

```bash
docker system df
docker image prune
docker builder prune --filter until=168h
```

`docker system prune -a --volumes` удаляет и тома, которые сейчас не использует ни один контейнер, — вместе с локальными
базами.

## Проверка примеров

Сравнение образов: PHP 8.4, один пакет `monolog` и PHPUnit, файл на 30 МБ в каталоге проекта; Docker с BuildKit.
Dockerfile и Compose со страницы собраны и запущены на заготовке с каталогами Laravel, без самого Laravel; монтирование
`.:/app` при этом отключено. Сравнение Alpine и
Debian — по памяти.

## См. также

- [Container Security](../../../security/infrastructure-security/container-security/index.md).
- [Kubernetes](../k8s/index.md) — запуск образов в кластере.

## Источники

- [Docker: Building best practices](https://docs.docker.com/build/building/best-practices/),
  [Optimize cache usage](https://docs.docker.com/build/cache/optimize/)
