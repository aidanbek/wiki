# Mutation Testing

Мутационное тестирование проверяет сами тесты. Инструмент вносит в код мелкое изменение (**мутант**): меняет `>` на
`>=`, `+` на `-`, удаляет вызов, подменяет возвращаемое значение — и запускает тесты. Если тесты остались зелёными,
изменение поведения никто не заметил: строка выполняется, но её результат не проверяется. Покрытие отвечает на
вопрос «какой код тесты исполняют», мутации — «какое поведение тесты проверяют».

Сверено с документацией Infection (метрики, конфигурация, опции командной строки, запуск в CI), Pest (Mutation
Testing) и Gremlins (декабрь 2026). Код на странице не запускался.

## Как это работает

1. Начальный прогон тестов с покрытием: инструмент узнаёт, какие тесты исполняют какую строку.
2. Генерация мутантов по синтаксическому дереву исходников.
3. Для каждого мутанта запускаются только тесты, покрывающие изменённую строку.
4. Мутант получает статус (названия ниже — в терминах Infection).

| Статус | Что произошло | Что это значит |
| --- | --- | --- |
| Killed | Хотя бы один тест упал | Поведение проверяется |
| Escaped (survived) | Все тесты прошли | Проверки нет или она слабая |
| Not covered | Строку не исполняет ни один тест | Пробел, видимый и по обычному покрытию |
| Timed out | Тесты не уложились в таймаут | Обычно бесконечный цикл; считается обнаруженным |
| Error | Мутант привёл к фатальной ошибке | Считается обнаруженным |

Типичные мутаторы:

| Группа | Пример | Какой пробел в тестах находит |
| --- | --- | --- |
| Границы условий | `>` → `>=`, `<` → `<=` | Нет теста на граничное значение |
| Отрицание условий | `===` → `!==`, `&&` → `\|\|` | Проверена только одна ветка |
| Арифметика | `+` → `-`, `*` → `/` | Результат расчёта не сравнивается с числом |
| Возвращаемые значения | `return true` → `return false`, `return $x` → `return null` | Тест проверяет «не упало» |
| Удаление вызова | Убран `$this->events->dispatch(...)` | Побочный эффект не проверяется |
| Числа и инкременты | `0` → `1`, `++` → `--` | Значения по умолчанию, счётчики, смещения |

## Пример: выживший мутант

```php
<?php

declare(strict_types=1);

namespace App\Domain\Delivery;

final readonly class FreeDeliveryPolicy
{
    public function __construct(private int $thresholdMinor)
    {
    }

    public function applies(int $cartTotalMinor): bool
    {
        return $cartTotalMinor >= $this->thresholdMinor;
    }
}
```

```php
<?php

declare(strict_types=1);

use App\Domain\Delivery\FreeDeliveryPolicy;

it('gives free delivery for large carts', function (): void {
    expect((new FreeDeliveryPolicy(20_000_00))->applies(35_000_00))->toBeTrue();
});

it('charges delivery for small carts', function (): void {
    expect((new FreeDeliveryPolicy(20_000_00))->applies(5_000_00))->toBeFalse();
});
```

Покрытие метода — 100%. Мутант, который выживает:

```diff
-        return $cartTotalMinor >= $this->thresholdMinor;
+        return $cartTotalMinor > $this->thresholdMinor;
```

Ни один тест не проверяет корзину ровно на пороге, а именно там ошибаются при правках. Мутанта убивает один тест:

```php
<?php

declare(strict_types=1);

use App\Domain\Delivery\FreeDeliveryPolicy;

it('gives free delivery exactly at the threshold', function (): void {
    expect((new FreeDeliveryPolicy(20_000_00))->applies(20_000_00))->toBeTrue();
});
```

## Метрики

Infection считает три показателя; обнаруженными (defeated) считаются убитые, упавшие с ошибкой и вышедшие по таймауту.

| Метрика | Формула | Что показывает |
| --- | --- | --- |
| MSI (Mutation Score Indicator) | Обнаруженные / все мутанты | Общая оценка: и непокрытый код, и слабые проверки |
| Mutation Code Coverage | (Все − непокрытые) / все | До какой доли мутантов тесты вообще доходят |
| Covered Code MSI | Обнаруженные / покрытые | Качество проверок там, где тесты есть |

Как читать сочетания:

- высокое покрытие строк и низкий Covered Code MSI — тесты исполняют код и мало что проверяют;
- высокий Covered Code MSI и низкий MSI — проверки хорошие, но код покрыт частично;
- порог в CI ставят на Covered Code MSI изменённых строк: он измеряет качество новых тестов и не штрафует за
  унаследованный непокрытый код.

## Infection (PHP)

Infection работает поверх PHPUnit (поддерживаются также PhpSpec, Codeception). Для сбора покрытия нужен Xdebug,
PCOV или phpdbg.

```json5
{
    "$schema": "vendor/infection/infection/resources/schema.json",
    "source": {
        "directories": ["app"],
        "excludes": ["Console/Kernel.php", "Providers", "{Http/Resources/.*}"]
    },
    "timeout": 10,
    "threads": "max",
    "testFrameworkExtraArgs": "--testsuite=Unit,Feature",
    "staticAnalysisTool": "phpstan",
    "minCoveredMsi": 80,
    "logs": {
        "text": "build/infection/infection.log",
        "html": "build/infection/infection.html",
        "summary": "build/infection/summary.log",
        "gitlab": "build/infection/gl-code-quality.json"
    },
    "mutators": {
        "@default": true,
        "global-ignoreSourceCodeByRegex": [
            "Log::.*",
            "\\$this->logger->.*"
        ],
        "MethodCallRemoval": {
            "ignore": ["App\\Http\\Middleware\\*"]
        }
    }
}
```

- Файл — `infection.json5`; общий вариант коммитят как `infection.json5.dist`, локальные переопределения — в
  `infection.json5` под `.gitignore`.
- `threads: "max"` — все ядра, кроме одного. Параллельные мутанты запускают тесты одновременно, поэтому набор обязан
  выдерживать параллельный запуск (см. [Integration Testing](../integration-testing/index.md)).
- `timeout` — секунды на один мутант; ставят выше времени самого медленного теста.
- `staticAnalysisTool: "phpstan"` прогоняет выживших мутантов через PHPStan: мутант, на который ругается анализатор,
  не требует теста.
- `global-ignoreSourceCodeByRegex` убирает мутации в строках, совпавших с выражением, — логирование, метрики.
  Точечно мутации отключают аннотациями `@infection-ignore-all` и `@infection-ignore <Mutator>` над методом или
  выражением; исключённые мутанты в MSI не участвуют.

Команды:

```shell
vendor/bin/infection --threads=max --show-mutations=50
vendor/bin/infection --git-diff-lines --min-covered-msi=80 --logger-gitlab=gl-code-quality.json
vendor/bin/infection --git-diff-filter=AM --only-covering-test-cases
vendor/bin/infection --coverage=build/coverage --skip-initial-tests
vendor/bin/infection --mutators=ConditionalBoundary,ConditionalNegotiation --dry-run
```

| Опция | Назначение |
| --- | --- |
| `--git-diff-lines` | Мутировать только добавленные и изменённые строки |
| `--git-diff-filter=AM` | Мутировать добавленные и изменённые файлы целиком |
| `--git-diff-base=<ref>` | База сравнения; с версии 0.35.11 в CI определяется автоматически, иначе `origin/HEAD` |
| `--min-msi`, `--min-covered-msi` | Пороги; при недоборе ненулевой код возврата |
| `--only-covering-test-cases` | Запускать только тест-кейсы, покрывающие строку (PHPUnit) |
| `--with-uncovered` | Мутировать и непокрытый код (по умолчанию он пропускается) |
| `--coverage=<dir>` | Взять готовое покрытие вместо начального прогона |
| `--skip-initial-tests` | Пропустить начальный прогон (вместе с `--coverage`) |
| `--map-source-class-to-test` | Запускать для `Foo.php` только `FooTest`; для режима diff |
| `--static-analysis-tool=phpstan` | Отсеивать мутантов, пойманных статическим анализом |
| `--logger-gitlab=<file>` | Отчёт Code Quality для GitLab |
| `--show-mutations=<n>` | Сколько диффов выживших мутантов печатать (по умолчанию 20) |

### Запуск на diff в GitLab CI

```yaml
infection:
  stage: test
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
  variables:
    GIT_DEPTH: 0
    XDEBUG_MODE: coverage
  script:
    - vendor/bin/infection
        --git-diff-lines
        --git-diff-base="$CI_MERGE_REQUEST_DIFF_BASE_SHA"
        --threads=max
        --min-covered-msi=80
        --ignore-msi-with-no-mutations
        --logger-gitlab=gl-code-quality.json
  artifacts:
    when: always
    reports:
      codequality: gl-code-quality.json
```

- Infection сам историю не дотягивает: в неглубоком клоне база сравнения недоступна. Либо `GIT_DEPTH: 0`, либо явный
  `git fetch` базового коммита в `before_script`.
- `--ignore-msi-with-no-mutations` не роняет джоб на MR, где менялись только миграции или конфиги.
- Отчёт `codequality` показывает выживших мутантов в виджете MR и в диффе.
- Полный прогон по всему `app` ставят в расписание (ночной конвейер): он занимает десятки минут и даёт тренд.

### Pest

У Pest мутации встроены в раннер; цель указывается в тестовом файле.

```php
<?php

declare(strict_types=1);

use App\Domain\Delivery\FreeDeliveryPolicy;

covers(FreeDeliveryPolicy::class);

it('gives free delivery exactly at the threshold', function (): void {
    expect((new FreeDeliveryPolicy(20_000_00))->applies(20_000_00))->toBeTrue();
});
```

```shell
vendor/bin/pest --mutate --parallel --min=80
vendor/bin/pest --mutate --covered-only --class='App\Domain\Delivery'
vendor/bin/pest --mutate --everything --covered-only --parallel
```

- `covers()` и `mutates()` задают классы для мутаций; `covers()` дополнительно ограничивает отчёт о покрытии.
- `--everything` мутирует весь проект без учёта `covers()`; документация советует сочетать с `--covered-only`.
- Термины Pest: tested (обнаружен), untested (выжил), uncovered (строку не исполняет ни один тест).
- `--ignore-min-score-on-zero-mutations` — аналог опции Infection для MR без мутируемого кода.
- Нужен Xdebug 3 или PCOV.

## Go

В стандартном инструментарии Go мутационного тестирования нет. Два живых варианта:

| Инструмент | Модель | Режим diff | Пороги |
| --- | --- | --- | --- |
| Gremlins (`go-gremlins/gremlins`) | Мутирует, собирает, запускает `go test` для покрывающего пакета | `--diff <ref>` | `--threshold-efficacy`, `--threshold-mcover` |
| go-mutesting (форк `avito-tech/go-mutesting`) | Мутирует файлы и вызывает exec-скрипт с тестами | Нет встроенного | Нет; score в выводе |

```shell
gremlins unleash --diff origin/main --threshold-efficacy 80 --workers 4 ./...
gremlins unleash --dry-run ./internal/pricing/...
gremlins unleash --tags integration --output mutations.json ./...
go-mutesting ./internal/pricing/...
```

```yaml
unleash:
  workers: 4
  timeout-coefficient: 5
  threshold:
    efficacy: 80
mutants:
  invert-logical:
    enabled: true
  invert-loopctrl:
    enabled: true
```

- Метрики Gremlins: test efficacy = KILLED / (KILLED + LIVED); mutator coverage = (KILLED + LIVED) / (KILLED + LIVED +
  NOT COVERED). Мутанты с таймаутом в обе метрики не входят.
- При недоборе порога код возврата 10 (efficacy) или 11 (coverage) — джоб CI падает.
- По умолчанию включены пять типов мутаций (арифметика, границы и отрицание условий, инкременты, инверсия знака);
  остальные включаются флагами или в `.gremlins.yaml`.
- `--dry-run` показывает мутантов без запуска тестов — быстрый способ оценить объём.
- Каждый мутант — это пересборка пакета, поэтому на больших модулях полный прогон долгий; в MR используют `--diff`.

## Эквивалентные мутанты и шум

Эквивалентный мутант меняет текст, но не поведение, и убить его нельзя:

```diff
-        for ($i = 0; $i < count($items); $i++) {
+        for ($i = 0; $i <= count($items) - 1; $i++) {
```

Что с ними делать:

- отключить шумный мутатор для класса или по регулярному выражению в конфигурации;
- включить статический анализ как фильтр: часть «выживших» ловит PHPStan по типам;
- не гнаться за 100%: порог 80–90% Covered Code MSI на критичных модулях оставляет место для эквивалентных;
- код, где мутации бессмысленны (логирование, метрики, тексты сообщений, DTO без логики), исключить целиком.

Выживший мутант — вопрос к коду так же часто, как к тестам. Если удаление строки ничего не ломает, строка может быть
мёртвой: лишняя проверка, недостижимая ветка, дублирующее присваивание.

## Где применять

| Код | Стоит ли |
| --- | --- |
| Расчёты: цены, скидки, комиссии, доставка, остатки | Да, порог на diff |
| Правила переходов статусов, политики доступа | Да |
| Парсеры и нормализация входных данных | Да, вместе с [property-based](../property-based/index.md) |
| Контроллеры, ресурсы, конфигурация | Низкая отдача: много мутантов, мало смысла |
| Код, покрытый только медленными feature-тестами | Дорого: каждый мутант — секунды; сначала вынести логику под unit-тесты |

## Типичные ошибки

- Полный прогон на каждый MR: двадцать минут, после чего джоб выключают.
- Порог на общий MSI унаследованного проекта: джоб красный с первого дня.
- Тесты, дописанные «чтобы убить мутанта», которые повторяют реализацию через моки.
- Мутации по feature-тестам с базой при непараллелящемся наборе.
- Выживших мутантов отключают аннотациями, не разбираясь.
- Mutation score как KPI команды: его начинают оптимизировать исключениями.

## Чек-лист

- Мутации идут на изменённых строках в MR, порог стоит на Covered Code MSI.
- Полный прогон — по расписанию, тренд виден.
- Исключены каталоги без логики; шумные мутаторы настроены в конфигурации.
- Набор тестов выдерживает параллельный запуск.
- Отчёт о выживших мутантах виден в MR.
- Для Go-модулей с расчётами настроен Gremlins с `--diff`.

## См. также

- [PHP Testing](../php-testing/index.md) — PHPUnit, Pest, покрытие.
- [Unit Testing](../unit-testing/index.md) — покрытие как вторичная метрика.
- [Test Strategies](../test-strategies/index.md) — место мутаций в конвейере.
- [Property-Based Testing](../property-based/index.md) — другой способ найти непроверенное поведение.
- [Static Analysis](../../languages/php/static-analysis/index.md) — PHPStan как фильтр мутантов.
- [Пайплайн Laravel-сервиса в GitLab CI](../../tools-and-setup/ci-cd/gitlab-ci/laravel-pipeline/index.md).

## Источники

- [Infection: Guide](https://infection.github.io/guide/index.html)
- [Infection: Usage and configuration](https://infection.github.io/guide/usage.html)
- [Infection: Command Line Options](https://infection.github.io/guide/command-line-options.html)
- [Infection: Using with CI](https://infection.github.io/guide/using-with-ci.html)
- [Infection: Mutators](https://infection.github.io/guide/mutators.html)
- [Pest: Mutation Testing](https://pestphp.com/docs/mutation-testing)
- [Gremlins: unleash](https://gremlins.dev/latest/usage/commands/unleash/) и
  [Configuration](https://gremlins.dev/latest/usage/configuration/)
- [avito-tech/go-mutesting](https://github.com/avito-tech/go-mutesting)
