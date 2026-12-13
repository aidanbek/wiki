# Static Analysis: PHPStan, Rector, форматтеры

Инструменты, которые проверяют и переписывают PHP-код без его запуска. Они решают разные задачи и не заменяют
друг друга:

| Инструмент | Что делает | Меняет код |
| --- | --- | --- |
| PHPStan (Psalm) | Ищет ошибки типов, несуществующие методы, мёртвый код | Нет (точечно — `--fix` с 2.3.5) |
| Rector | Автоматический рефакторинг на уровне AST: апгрейд версии PHP, типы, упрощения | Да |
| PHP-CS-Fixer, Pint | Форматирование и стиль | Да |

Порядок в CI обычно такой: форматтер в режиме проверки → PHPStan → тесты. Rector запускают осознанно, отдельным
изменением, а в CI — только в `--dry-run`, если нужно удерживать уже достигнутое состояние.

Версии на декабрь 2026: PHPStan 2.4, Larastan 3.x, PHP-CS-Fixer 3.95, Pest/PHPUnit — в
[PHP Testing](../../../testing/php-testing/index.md).

## PHPStan: уровни

Уровни накопительные: каждый включает проверки предыдущих. Шкала PHPStan 2.x — от 0 до 10:

| Уровень | Что добавляет |
| --- | --- |
| 0 | Неизвестные классы и функции, методы на `$this`, число аргументов, всегда неопределённые переменные |
| 1 | Возможно неопределённые переменные, неизвестные магические методы и свойства у классов с `__call`/`__get` |
| 2 | Неизвестные методы на всех выражениях, а не только на `$this`; проверка PHPDoc |
| 3 | Типы возврата и типы, присваиваемые свойствам |
| 4 | Базовый мёртвый код: всегда ложные `instanceof`, недостижимые ветки и код после `return` |
| 5 | Типы аргументов при вызове функций и методов |
| 6 | Отсутствующие объявления типов |
| 7 | Частично неверные union-типы: метод есть не у всех вариантов union |
| 8 | Вызов методов и доступ к свойствам на nullable-типах |
| 9 | Строгость к явному `mixed`: его можно только передать в другой `mixed` |
| 10 | Добавлен в 2.0: то же для неявного `mixed` (там, где тип не указан) |

- Без конфигурационного файла уровень по умолчанию 0; при наличии конфига уровень нужно задать явно.
- `level: max` — псевдоним высшего уровня: удобно в новом проекте, но обновление PHPStan может принести новые
  ошибки.
- Практические рубежи: 5 — проверяются типы аргументов, с этого уровня находятся настоящие баги; 6 — требует
  объявлять типы, включая значения массивов (`array<string, int>`); 8 — заставляет обрабатывать `null` и убирает
  класс ошибок `Call to a member function on null`; 9–10 — борьба с `mixed`, дорогая в коде, который читает JSON
  и массивы запросов без DTO.

## Конфигурация

```neon
includes:
    - vendor/larastan/larastan/extension.neon
    - phpstan-baseline.neon

parameters:
    level: 8
    paths:
        - app
        - tests
    excludePaths:
        analyse:
            - app/Legacy/*
    tmpDir: var/phpstan
    treatPhpDocTypesAsCertain: false
    reportUnmatchedIgnoredErrors: true
    checkModelProperties: true
    parallel:
        maximumNumberOfProcesses: 4
    ignoreErrors:
        -
            identifier: missingType.iterableValue
            path: app/Http/Resources/*
```

```shell
vendor/bin/phpstan analyse --memory-limit=1G
vendor/bin/phpstan analyse app/Orders --error-format=gitlab
vendor/bin/phpstan analyse --generate-baseline
```

- `paths` из конфига заменяются путями из командной строки, а не объединяются с ними.
- `excludePaths.analyse` исключает файлы из анализа, но оставляет их для обнаружения символов;
  `analyseAndScan` исключает полностью.
- `treatPhpDocTypesAsCertain` (по умолчанию `true`): PHPDoc-типу верят как нативному, и проверка
  `if ($x === null)` для параметра с `@param string` считается всегда ложной. В коде, который получает данные
  извне, это ломает защитные проверки — тогда ставят `false`.
- `tmpDir` (по умолчанию системный temp + `/phpstan`) — кэш результатов; в CI его стоит кэшировать между
  запусками.
- `parallel.maximumNumberOfProcesses` — 8 по умолчанию; в контейнере с лимитом CPU уменьшают.
- `phpVersion` определяется из `composer.json`, если не задан.

Игнорирование ошибок — в порядке предпочтения:

```php
function legacyTotal(array $rows): int
{
    return array_sum($rows); // @phpstan-ignore return.type (rows are validated upstream)
}
```

- Inline `@phpstan-ignore <identifier> (причина)` — привязано к месту и к конкретной ошибке. Идентификатор
  печатается в табличном выводе рядом с ошибкой.
- `ignoreErrors` с `identifier` и `path` — для класса ошибок в известном каталоге.
- Регулярное выражение по `message` — хрупко: ломается при изменении текста сообщения.
- `@phpstan-ignore-line` и `@phpstan-ignore-next-line` глушат все ошибки строки, включая будущие.

### Bleeding edge

По обещанию обратной совместимости PHPStan не добавляет новые правила и не меняет смысл уровней в минорных и
патч-версиях: новые категории ошибок появляются только в мажорной. Чтобы правила, написанные между мажорными
версиями, не лежали без дела, они выходят в минорных релизах выключенными, а включает их один файл:

```neon
includes:
    - vendor/larastan/larastan/extension.neon
    - phar://phpstan.phar/conf/bleedingEdge.neon
    - phpstan-baseline.neon
```

- Bleeding edge — предварительная версия следующего мажорного релиза: всё, что в нём есть, станет поведением по
  умолчанию в следующей мажорной версии.
- Содержимое — набор флагов `featureToggles` в `conf/bleedingEdge.neon` репозитория phpstan-src. В ветке 2.1.x
  это, например, `checkPrintfParameterTypes`, `reportTooWideBool`, `checkGenericIterableClasses`, `internalTag`,
  `reportMethodPurityOverride`, `unusedLabel`. Каждый новый флаг упоминается в release notes минорной версии.
- Гарантия «минорная версия не приносит новых ошибок» с этим файлом не действует: `composer update` может
  добавить ошибки в CI. Версия PHPStan при этом всё равно закреплена в `composer.lock`, поэтому ошибки приходят
  вместе с осознанным обновлением, а не сами.
- Отдельный флаг, который мешает, выключается в своём конфиге: `parameters.featureToggles.<имя>: false`.
- Без bleeding edge вывод типов тоже не заморожен: исправления в нём выходят в минорных версиях и могут как
  убрать старые ошибки, так и показать новые.

Когда включать: в новом проекте — сразу, вместе с высоким уровнем; в существующем — когда baseline под контролем.
Выигрыш в том, что переход на следующую мажорную версию перестаёт быть событием: новые правила приходят
порциями по несколько ошибок, а не одним списком на сотни строк. Не включать стоит там, где обновление
зависимостей автоматизировано и красный CI из-за нового правила некому разбирать.

## Baseline и как от него уходить

Baseline — файл со списком существующих ошибок, которые PHPStan перестаёт показывать. Он позволяет включить
высокий уровень на старом коде и требовать чистоты только от нового.

```shell
vendor/bin/phpstan analyse --generate-baseline
vendor/bin/phpstan analyse --generate-baseline phpstan-baseline.php
vendor/bin/phpstan analyse --fix
```

Файл по умолчанию — `phpstan-baseline.neon`; вариант с `.php` быстрее разбирается на больших списках. Каждая
запись хранит сообщение, путь и `count` — число вхождений в файле.

Как baseline деградирует: кто-то перегенерирует его, чтобы «починить» CI, и новые ошибки молча попадают в
список. Правила, которые это предотвращают:

- Baseline не перегенерируется вместе с изменением кода. Новая неустранимая ошибка — это inline
  `@phpstan-ignore` с причиной, а не строка в baseline.
- `reportUnmatchedIgnoredErrors: true` (поведение по умолчанию): исправил ошибку — PHPStan требует убрать
  запись. `--fix` (с 2.3.5) удаляет устаревшие записи сам. Так baseline может только уменьшаться.
- В ревью рост baseline — отдельный вопрос к автору.

Как уменьшать:

- Сгруппировать записи по идентификатору и начать с массовых и механических: `missingType.*` закрывается
  добавлением типов, значительную часть сделает Rector (`typeDeclarations`).
- Идти по каталогам: модуль, который сейчас активно меняют, чистится целиком и исключается из baseline.
- Документация PHPStan оценивает разумный размер baseline в десятки–сотни ошибок; если их тысячи, лучше понизить
  уровень, чем жить со списком, который никто не читает.
- Поднимать уровень по одному: перегенерировать baseline на новом уровне отдельным изменением без правок кода.

## Типы в PHPDoc

PHPDoc нужен там, где нативная система типов не выражает нужное: содержимое массивов, generics, уточнённые
скаляры.

| Запись | Смысл |
| --- | --- |
| `list<Order>` | Массив с ключами 0..n-1 без пропусков |
| `array<string, int>` | Ключ и значение |
| `non-empty-list<string>`, `non-empty-array<int, User>` | То же, но гарантированно не пустой |
| `array{id: int, name: string, email?: string}` | Array shape; `?` — необязательный ключ. По умолчанию sealed: лишние ключи запрещены |
| `array{id: int, ...}` | Unsealed shape: возможны другие ключи |
| `object{id: int, name?: string}` | Object shape |
| `int<0, 100>`, `positive-int`, `non-empty-string`, `numeric-string` | Уточнённые скаляры |
| `'asc'\|'desc'`, `Status::*` | Литералы и множество констант класса |
| `class-string<T>` | Строка с именем класса `T` |
| `key-of<self::MAP>`, `value-of<self::MAP>` | Ключи и значения константного массива |
| `callable(int): string`, `\Closure(int, int): string` | Сигнатура callable |
| `($flag is true ? string : null)` | Условный тип возврата |

Generics объявляются через `@template`; граница задаётся словом `of`:

```php
/**
 * @template T of object
 */
final class TypedCollection
{
    /** @var list<T> */
    private array $items = [];

    /**
     * @param T $item
     */
    public function add(object $item): void
    {
        $this->items[] = $item;
    }

    /**
     * @return T|null
     */
    public function first(): ?object
    {
        return $this->items[0] ?? null;
    }

    /**
     * @template R
     * @param callable(T): R $fn
     * @return list<R>
     */
    public function map(callable $fn): array
    {
        return array_map($fn, $this->items);
    }
}

/**
 * @template T of object
 * @param class-string<T> $class
 * @param array<string, mixed> $attributes
 * @return T
 */
function make(string $class, array $attributes = []): object
{
    return new $class(...$attributes);
}

/**
 * @phpstan-type OrderRow array{id: int, total: int, coupon?: string}
 * @param list<OrderRow> $rows
 * @return array<int, int>
 */
function totalsById(array $rows): array
{
    return array_column($rows, 'total', 'id');
}
```

- `make(User::class)` PHPStan выведет как `User` — это паттерн для контейнеров, фабрик и репозиториев.
- Наследник фиксирует параметр через `@extends Parent<Concrete>`, реализация интерфейса — через
  `@implements`, трейт — через `@use`. Без этого на уровне 6+ будет ошибка о неуказанном generic-типе.
- `@phpstan-type` объявляет локальный псевдоним, `@phpstan-import-type Name from OtherClass` импортирует его.
- Array shape хорош на границе (ответ API, строка БД). Если shape начинает ходить между слоями, это сигнал
  заменить его на DTO с нативными типами.
- Шаблоны по умолчанию инвариантны: `Collection<Dog>` не подходит туда, где ждут `Collection<Animal>`. Для
  коллекций только на чтение есть `@template-covariant`.

## Larastan

Расширение PHPStan для Laravel: без него анализатор не понимает магию Eloquent, фасады и контейнер. Larastan
3.x требует PHP 8.2+, PHPStan `^2.4` и поддерживает Laravel 11–13.

```shell
composer require --dev "larastan/larastan:^3.0"
```

Подключается строкой `vendor/larastan/larastan/extension.neon` в `includes`. Что даёт:

- Типы свойств моделей из миграций и `casts()`, возвращаемые типы builder-методов, scopes, отношений.
- `checkModelProperties` (по умолчанию `false`): проверяет имена колонок, переданные строками в `where()`,
  `update()` и подобные методы.
- Миграции сканируются из `database/migrations`, дампы схемы — из `database/schema`; другие пути задаются
  параметрами `databaseMigrationsPath` и `squashedMigrationsPath`.

Ограничение: парсер SQL-дампов ориентирован на диалект MySQL, для дампов PostgreSQL в документации описан
отдельный путь. Если типы свойств моделей выводятся неверно, первым делом проверяют, видит ли Larastan схему.

## PHPStan и Psalm

| | PHPStan | Psalm |
| --- | --- | --- |
| Шкала | 0 (мягко) → 10 (строго) | 8 (мягко) → 1 (строго), по умолчанию 2 |
| Baseline | Есть | Есть |
| Отличие | Расширения, идентификаторы ошибок, `--fix` | Taint-анализ (поиск путей от пользовательского ввода до опасных вызовов) |

Синтаксис PHPDoc-типов у них в основном общий, поэтому библиотека с аннотациями `@template` проверяется обоими.
Держать оба анализатора в одном приложении обычно не окупается: два baseline и два набора ложных срабатываний.
Для Laravel-проекта выбор по умолчанию — PHPStan с Larastan.

## Rector

Переписывает код по правилам: обновление синтаксиса под новую версию PHP, добавление типов, удаление мёртвого
кода.

```php
<?php

declare(strict_types=1);

use Rector\Config\RectorConfig;

return RectorConfig::configure()
    ->withPaths([
        __DIR__ . '/app',
        __DIR__ . '/tests',
    ])
    ->withPhpSets()
    ->withPreparedSets(
        deadCode: true,
        typeDeclarations: true,
    );
```

```shell
vendor/bin/rector process --dry-run
vendor/bin/rector process
```

- `withPhpSets()` без аргументов берёт версию PHP из `composer.json` и применяет правила до неё включительно.
- Prepared sets (`deadCode`, `codeQuality`, `codingStyle`, `naming`, `privatization`, `typeDeclarations`)
  включают все правила набора сразу. На существующем проекте документация советует уровни
  (`withTypeCoverageLevel(0)` и рост по единице), чтобы каждый запуск давал обозримый дифф.
- После Rector запускают форматтер: он не следит за стилем результата.
- Rector и PHPStan дополняют друг друга: `typeDeclarations` закрывает сотни ошибок `missingType.*` из baseline
  механически, а PHPStan после этого проверяет, что добавленные типы согласованы.

## PHP-CS-Fixer и Pint

PHP-CS-Fixer — форматтер с набором правил и rule sets (`@PER-CS`, `@PSR12`, `@Symfony`). Pint — обёртка Laravel
над PHP-CS-Fixer с пресетами и конфигом в JSON.

```php
<?php

declare(strict_types=1);

$finder = PhpCsFixer\Finder::create()->in([
    __DIR__ . '/app',
    __DIR__ . '/tests',
]);

return (new PhpCsFixer\Config())
    ->setRiskyAllowed(true)
    ->setRules([
        '@PER-CS' => true,
        'declare_strict_types' => true,
        'no_unused_imports' => true,
    ])
    ->setFinder($finder);
```

```shell
vendor/bin/php-cs-fixer check --diff --config=.php-cs-fixer.dist.php
vendor/bin/php-cs-fixer fix --config=.php-cs-fixer.dist.php
```

`check` — сокращение для `fix --dry-run`; код возврата 8 означает, что есть файлы для исправления. Правила,
меняющие поведение (как `declare_strict_types`), помечены risky и требуют `setRiskyAllowed(true)`.

Pint:

```json
{
    "preset": "per",
    "rules": {
        "declare_strict_types": true,
        "no_unused_imports": true
    },
    "exclude": [
        "bootstrap/cache"
    ]
}
```

```shell
vendor/bin/pint --test
vendor/bin/pint --dirty
vendor/bin/pint --diff=main
```

Пресеты Pint: `laravel` (по умолчанию), `per`, `psr12`, `symfony`, `empty`. `--test` только проверяет и
возвращает ненулевой код, `--dirty` обрабатывает файлы с незакоммиченными изменениями, `--diff=main` — файлы,
отличающиеся от ветки.

Что выбрать: Pint — если хватает пресета и пары правил, а проект на Laravel; PHP-CS-Fixer напрямую — если нужен
свой finder, собственные фиксеры или общий конфиг для нескольких репозиториев, не все из которых на Laravel.
Запускать оба на одном коде нельзя: они будут переписывать результат друг друга.

## См. также

- [Composer](../composer/index.md) — scripts как единая точка запуска проверок.
- [Standards](../standards/index.md) — PSR и PER Coding Style.
- [Система типов](../basics/type-system.md) — нативные типы PHP.
- [Code Review](../../../engineering-practices/code-review/index.md) — что оставить автоматике, а что людям.
- [Пайплайн Laravel-сервиса в GitLab CI](../../../tools-and-setup/ci-cd/gitlab-ci/laravel-pipeline/index.md) —
  PHPStan и PHP-CS-Fixer как джобы.

## Источники

- [PHPStan: Rule Levels](https://phpstan.org/user-guide/rule-levels)
- [PHPStan: Config Reference](https://phpstan.org/config-reference)
- [PHPStan: The Baseline](https://phpstan.org/user-guide/baseline)
- [PHPStan: Ignoring Errors](https://phpstan.org/user-guide/ignoring-errors)
- [PHPStan: What is Bleeding Edge?](https://phpstan.org/blog/what-is-bleeding-edge),
  [Backward Compatibility Promise](https://phpstan.org/user-guide/backward-compatibility-promise) и
  [conf/bleedingEdge.neon](https://github.com/phpstan/phpstan-src/blob/2.1.x/conf/bleedingEdge.neon)
- [PHPStan: PHPDoc Types](https://phpstan.org/writing-php-code/phpdoc-types) и
  [Generics in PHP using PHPDocs](https://phpstan.org/blog/generics-in-php-using-phpdocs)
- [Larastan](https://github.com/larastan/larastan)
- [Rector: Documentation](https://getrector.com/documentation) и [Set Lists](https://getrector.com/documentation/set-lists)
- [PHP-CS-Fixer: Usage](https://cs.symfony.com/doc/usage.html), [Laravel Pint](https://laravel.com/docs/13.x/pint),
  [Psalm: Error levels](https://psalm.dev/docs/running_psalm/error_levels/)
