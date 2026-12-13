# Composer

Менеджер зависимостей PHP: разрешает граф версий, скачивает пакеты в `vendor/` и генерирует автозагрузчик.
Страница описывает поведение Composer 2.11 (текущая ветка на декабрь 2026); где возможность появилась недавно,
версия указана.

## composer.json против composer.lock

| | `composer.json` | `composer.lock` |
| --- | --- | --- |
| Что хранит | Ограничения версий (`^13.0`) | Точные версии всего графа, URL архивов, хеши |
| Кто пишет | Разработчик | Composer при `update`/`require`/`remove` |
| Кто читает | `update` | `install` |

- Приложение коммитит `composer.lock`: все окружения и CI получают одинаковые версии, а выкладка не превращается
  в незаметное обновление зависимостей.
- Библиотека тоже может коммитить lock для своих разработчиков и CI, но у потребителей он не действует:
  учитывается только `require` из её `composer.json`. Поэтому в библиотеке ограничения должны быть широкими и
  честными.
- Если `composer.json` поменяли, а lock не обновили, `install` выдаёт предупреждение об устаревшем lock-файле.
  `composer validate` в CI превращает это в ошибку.

## install против update

| Команда | Что делает | Где запускать |
| --- | --- | --- |
| `composer install` | Ставит ровно то, что записано в lock; без lock разрешает зависимости и создаёт его | CI, сборка образа, прод |
| `composer update` | Заново разрешает граф по `composer.json`, пишет новый lock | Только у разработчика, осознанно |
| `composer update vendor/pkg` | Обновляет один пакет, остальное не трогает | Точечное обновление |
| `composer update vendor/pkg -w` | Плюс его зависимости, кроме корневых требований | Когда пакету нужны новые транзитивные версии |
| `composer update vendor/pkg -W` | Плюс зависимости, включая корневые требования | Когда `-w` упирается в конфликт |
| `composer require vendor/pkg` | Дописывает ограничение в json и обновляет этот пакет | Добавление зависимости |

Сборка для прода:

```shell
composer install --no-dev --no-interaction --prefer-dist --classmap-authoritative
composer check-platform-reqs --no-dev
```

`update` без аргументов в рабочей ветке — источник нерелевантных изменений в диффе: обновится всё, что позволяет
`composer.json`. Полезные флаги: `--dry-run` показывает, что изменится; `--minimal-changes` (`-m`) меняет только
необходимое; `--patch-only` разрешает только patch-обновления; `--prefer-lowest` ставит минимальные допустимые
версии — так библиотеки проверяют, что нижние границы в `require` настоящие.

## Ограничения версий

| Запись | Диапазон | Комментарий |
| --- | --- | --- |
| `1.2.3` | ровно 1.2.3 | Конфликтует с любым другим требованием |
| `^1.2.3` | `>=1.2.3 <2.0.0` | Рекомендуемый оператор: всё, что по semver не ломает совместимость |
| `^0.3` | `>=0.3.0 <0.4.0` | До 1.0 минорная версия считается ломающей |
| `^0.0.3` | `>=0.0.3 <0.0.4` | |
| `~1.2` | `>=1.2 <2.0.0` | Расти может последняя указанная цифра |
| `~1.2.3` | `>=1.2.3 <1.3.0` | Только patch-версии |
| `1.0.*` | `>=1.0 <1.1` | |
| `>=1.0 <1.1 \|\| >=1.2` | Объединение диапазонов | Пробел или запятая — AND, `\|\|` — OR |
| `1.0 - 2.0` | `>=1.0.0 <2.1` | Неполная правая граница дополняется wildcard |

`^1.2` и `~1.2` совпадают, а `^1.2.3` и `~1.2.3` — нет: тильда с тремя цифрами запирает минорную версию.
Неограниченное сверху `>=1.0` пропустит ломающую мажорную версию.

## Автозагрузка

```json
{
    "name": "acme/shop",
    "type": "project",
    "require": {
        "php": "^8.4",
        "ext-pdo": "*"
    },
    "autoload": {
        "psr-4": {
            "App\\": "app/"
        },
        "files": [
            "app/helpers.php"
        ]
    },
    "autoload-dev": {
        "psr-4": {
            "Tests\\": "tests/"
        }
    },
    "config": {
        "sort-packages": true,
        "optimize-autoloader": true
    }
}
```

- `psr-4` — префикс неймспейса на каталог: `App\Models\User` ищется в `app/Models/User.php`. Новый класс виден
  сразу, но автозагрузчик проверяет файловую систему.
- `classmap` — Composer сканирует каталоги и строит таблицу «класс → файл»; годится для кода без PSR-4. Новый
  класс появится только после `composer dump-autoload`.
- `files` — файлы, подключаемые на каждый запрос (глобальные функции). Каждый такой файл — постоянная цена.
- Расширения (`ext-*`) и версию PHP объявляют в `require`: тогда нехватка обнаружится при установке, а не в
  рантайме.

Уровни оптимизации для прода:

| Уровень | Как включить | Эффект | Цена |
| --- | --- | --- | --- |
| 1. Class map | `-o` / `--optimize-autoloader`, `config.optimize-autoloader` | PSR-4 превращается в classmap, известные классы находятся без обращения к диску | Нет; но отсутствующий класс всё равно ищется по PSR-4 |
| 2A. Authoritative | `-a` / `--classmap-authoritative` | Класса нет в карте — значит, его нет; диск не трогается | Классы, сгенерированные в рантайме, не загрузятся |
| 2B. APCu | `--apcu-autoloader` | Кэш найденных и не найденных классов в APCu | Нужен APCu; с 2A не сочетается |

В разработке оптимизации не включают: новый класс перестаёт находиться до пересборки карты. Симптом забытого
`-a` в dev-окружении — `Class not found` для только что созданного файла.

## Scripts

```json
{
    "scripts": {
        "test": "@php vendor/bin/phpunit",
        "stan": "@php vendor/bin/phpstan analyse --memory-limit=1G",
        "check": [
            "@composer validate --strict",
            "@stan",
            "@test"
        ],
        "post-autoload-dump": [
            "@php artisan package:discover --ansi"
        ]
    },
    "scripts-descriptions": {
        "check": "Static analysis and tests"
    },
    "config": {
        "process-timeout": 600
    }
}
```

- Скрипт вызывается как `composer check`; `@имя` ссылается на другой скрипт, `@php` запускает тот же бинарник
  PHP, под которым работает Composer, `@composer` — сам Composer.
- Событийные скрипты (`post-install-cmd`, `post-update-cmd`, `post-autoload-dump`) выполняются только для
  корневого пакета: скрипты зависимостей Composer не запускает.
- Таймаут процесса по умолчанию — 300 секунд; длинные проверки обрываются, пока не поднять `process-timeout`.
- Единые имена скриптов (`test`, `stan`, `check`) дают одну точку входа локально и в CI: конфиги и флаги
  инструментов живут в одном месте.

## Приватные и path-репозитории

```json
{
    "repositories": [
        {
            "type": "vcs",
            "url": "git@gitlab.example.org:acme/billing-sdk.git"
        },
        {
            "type": "composer",
            "url": "https://packages.example.org",
            "only": ["acme/*"]
        },
        {
            "type": "path",
            "url": "../packages/core",
            "options": {
                "symlink": true
            }
        }
    ],
    "require": {
        "acme/billing-sdk": "^2.1",
        "acme/core": "*"
    }
}
```

- `vcs` — Composer читает теги и ветки репозитория напрямую. Просто, но каждое разрешение зависимостей ходит в
  git-хостинг.
- `composer` — репозиторий в формате Packagist (приватный Packagist, Satis, реестр пакетов GitLab). Быстрее и
  отдаёт zip-архивы.
- `path` — локальный каталог, по возможности через symlink: правки в пакете видны приложению сразу. Версия
  берётся из checkout-а VCS или задаётся в `options.versions`; иначе считается `dev-master`. Path-репозиторий
  удобен для разработки пакета рядом с приложением, но lock с ним не воспроизводим на другой машине — в основной
  ветке приложения должна стоять тегированная версия из `vcs` или `composer`-репозитория.

Dependency confusion: в Composer 2 все репозитории канонические — пакет берётся из первого репозитория, где он
найден, и версия с тем же именем на packagist.org не рассматривается. `"canonical": false` это отключает.
Фильтры `only` и `exclude` дополнительно ограничивают, какие имена репозиторий вообще может отдавать.

Учётные данные лежат в `auth.json` (проектный — в `.gitignore`, или глобальный) либо в переменной
`COMPOSER_AUTH`:

```shell
composer config --global gitlab-token.gitlab.example.org "$TOKEN"
```

Токену GitLab нужен scope `read_api` или `api`; для собственного инстанса домен добавляют в `gitlab-domains`.
В `composer.json` токены не пишут.

## Безопасность: audit и policy

```shell
composer audit
composer audit --locked --no-dev --format=json
```

`audit` сверяет пакеты с базой advisories (по умолчанию — API packagist.org), находит заброшенные и помеченные
как malware. Код возврата: 0 — чисто, 1 — есть находки. `--locked` проверяет lock, а не `vendor/` — так аудит
можно гонять без установки зависимостей.

Что изменилось в последних версиях:

- 2.9 (ноябрь 2025): `update`/`require` по умолчанию не ставят версии с известными advisories.
- 2.10 (май 2026): настройки собраны в блок `config.policy` (прежний `config.audit` считается устаревшим);
  пакеты с malware блокируются и на `install`.
- 2.11 (октябрь 2026): политика `cooldown` — свежие релизы не рассматриваются заданный срок, что защищает от
  скомпрометированных версий, которые обычно отзывают за часы или дни.

```json
{
    "config": {
        "policy": {
            "cooldown": {
                "period": "7 days"
            }
        },
        "allow-plugins": {
            "phpstan/extension-installer": true
        }
    }
}
```

`allow-plugins` (с 2.2) — белый список плагинов, которым разрешено исполнять код во время работы Composer; по
умолчанию не разрешён никто. Общий контекст — в [supply chain](../../../security/supply-chain/index.md).

## Platform config

```json
{
    "config": {
        "platform": {
            "php": "8.4.0"
        }
    }
}
```

`config.platform` подменяет версию PHP и расширений при разрешении зависимостей: у разработчика локально 8.6, а
граф собирается под прод с 8.4. Оборотная сторона — Composer перестаёт проверять реальную платформу, поэтому в
выкладке нужен `composer check-platform-reqs`: он игнорирует `config.platform` и смотрит на фактические версии.
`--ignore-platform-req=ext-foo` — разовый обход для отсутствующего локально расширения; `--ignore-platform-reqs`
целиком в CI скрывает настоящие несовместимости.

## Разбор проблем

Кто притащил пакет:

```shell
composer why psr/log
composer why psr/log --tree
```

Почему не ставится нужная версия или нельзя поднять PHP:

```shell
composer why-not laravel/framework 13.0
composer why-not php 8.6
```

`why-not` (он же `prohibits`) печатает пакеты, чьи ограничения блокируют запрошенную версию, в виде
`vendor/pkg v1.6.0 requires php (~8.3.0 || ~8.4.0)`. Дальше два пути: обновить блокирующий пакет вместе с
целевым (`composer update a/b c/d -W`) или убедиться, что новой версии блокирующего пакета ещё нет.

| Симптом | Что проверить |
| --- | --- |
| `Your requirements could not be resolved` | Читать с конца: последний блок называет конфликтующую пару. Затем `why-not` на нужную версию |
| Пакет не обновляется до ожидаемой версии | `composer why-not vendor/pkg X.Y`; `composer outdated --direct` |
| Предупреждение об устаревшем lock | json правили руками: `composer update --lock` пересчитает хеш, не меняя версий |
| `Class not found` после добавления класса | `composer dump-autoload`; проверить регистр и соответствие пути неймспейсу (PSR-4 чувствителен к регистру на Linux) |
| Конфликт в `composer.lock` при merge | Не править руками: взять lock целевой ветки и повторить свой `require`/`update` |
| Версия не блокируется advisory, хотя должна | `composer audit --locked`; проверить `config.policy` и переменную `COMPOSER_POLICY` |
| Исчерпана память | `COMPOSER_MEMORY_LIMIT=-1 composer update`; проверить, что Xdebug выключен |

`composer diagnose` проверяет сеть, версии и настройки; `composer show -t` печатает дерево зависимостей;
`composer bump` поднимает нижние границы в `composer.json` до установленных версий (для приложений, не для
библиотек).

## См. также

- [Standards](../standards/index.md) — PSR-4 и остальные PSR.
- [Static Analysis](../static-analysis/index.md) — инструменты, которые ставятся через Composer.
- [Supply Chain Security](../../../security/supply-chain/index.md) — атаки на цепочку поставки.
- [GitLab CI](../../../tools-and-setup/ci-cd/gitlab-ci/laravel-pipeline/index.md) — пайплайн Composer-пакета,
  [кэш Composer](../../../tools-and-setup/ci-cd/gitlab-ci/cache-and-artifacts/index.md).

## Источники

- [Composer: Basic usage](https://getcomposer.org/doc/01-basic-usage.md)
- [Composer: Command-line interface](https://getcomposer.org/doc/03-cli.md)
- [Composer: Versions and constraints](https://getcomposer.org/doc/articles/versions.md)
- [Composer: Autoloader optimization](https://getcomposer.org/doc/articles/autoloader-optimization.md)
- [Composer: Repositories](https://getcomposer.org/doc/05-repositories.md) и
  [Repository priorities](https://getcomposer.org/doc/articles/repository-priorities.md)
- [Composer: Config](https://getcomposer.org/doc/06-config.md) — `policy`, `platform`, `allow-plugins`.
- [Composer: Scripts](https://getcomposer.org/doc/articles/scripts.md)
- [Composer CHANGELOG](https://github.com/composer/composer/blob/main/CHANGELOG.md)
