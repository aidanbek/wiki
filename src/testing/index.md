# Testing

Раздел о том, как автоматическими проверками получать ответ на вопрос «можно ли это выкатывать» — быстро и так,
чтобы ответу можно было верить. Каждый вид теста закрывает свой класс дефектов и стоит своих денег; стратегия
состоит в том, чтобы ставить проверку на самый дешёвый уровень, способный поймать данный дефект. Примеры в разделе —
на PHP 8 / Laravel (PHPUnit, Pest) и Go, конвейер — GitLab CI.

## Карта раздела

### Стратегия и процесс

| Страница | О чём |
| --- | --- |
| [Test Strategies](test-strategies/index.md) | Пирамида, трофей, соты; что на каком уровне проверять в Laravel-сервисе; раскладка по конвейеру; метрики |
| [TDD](tdd/index.md) | Цикл Red-Green-Refactor, список тестов, двойной цикл с приёмочным тестом, где не применять |
| [BDD](bdd/index.md) | Обсуждение примеров, Gherkin, Behat, запись сценариев в Pest, когда Gherkin не нужен |

### Уровни

| Страница | О чём |
| --- | --- |
| [Unit Testing](unit-testing/index.md) | Что считать unit, свойства хорошего теста, покрытие, изоляция процессов |
| [Integration Testing](integration-testing/index.md) | Тесты с PostgreSQL, Redis, Elasticsearch, RabbitMQ; изоляция данных; миграции; Testcontainers и `services` |
| [Contract Testing](contract-testing/index.md) | Pact, контракты сообщений шины, проверка по OpenAPI, `can-i-deploy` |
| [E2E Testing](e2e-testing/index.md) | Playwright: локаторы, изоляция, авторизация, Page Object, шардинг и ретраи |
| [Load Testing](load-testing/index.md) | Открытая и закрытая модель, coordinated omission, k6, thresholds как SLO |
| [Тестирование в проде](testing-in-production/index.md) | Синтетические проверки, smoke после выката, канареечный анализ, флаги, теневой трафик |

### Техники

| Страница | О чём |
| --- | --- |
| [Mocking](mocking/index.md) | Пять видов дублёров, проверка состояния и поведения, что подменять, фейки Laravel |
| [Тестовые данные](test-data/index.md) | Фабрики Eloquent, builder и object mother, фикстуры, справочники, обезличенные слепки |
| [Property-Based Testing](property-based/index.md) | Свойства и генераторы, shrinking, rapid и `testing/quick` в Go, Eris в PHP |
| [Fuzzing](fuzzing/index.md) | `go test -fuzz`, корпус, оракулы, запуск по расписанию, PHP-Fuzzer |
| [Snapshot Testing](snapshot-testing/index.md) | Эталоны в Pest, PHPUnit и Go, нормализация, правила обновления |
| [Mutation Testing](mutation-testing/index.md) | Infection, мутации в Pest, Gremlins; MSI; запуск на diff в CI |

### Качество набора и инструменты

| Страница | О чём |
| --- | --- |
| [Flaky-тесты](flaky-tests/index.md) | Причины нестабильности, воспроизведение, карантин, ретраи, измерение |
| [PHP Testing](php-testing/index.md) | PHPUnit и Pest, тесты с БД и HTTP в Laravel, фейки, параллельный запуск |
| [Testing and Profiling в Go](../languages/go/testing-and-profiling/index.md) | `testing`, table-driven, `-race`, бенчмарки, профилирование |

## Какой вид теста какой вопрос закрывает

| Вопрос | Вид теста | Где запускается |
| --- | --- | --- |
| Правильно ли считается правило (цена, скидка, переход статуса)? | [Unit](unit-testing/index.md) | Локально, MR |
| Верно ли для любых входов, а не только для моих примеров? | [Property-based](property-based/index.md) | MR; больше итераций ночью |
| Работает ли SQL, запрос к поиску, обработчик очереди с настоящей зависимостью? | [Интеграционный](integration-testing/index.md) | MR |
| Проходит ли миграция и совместима ли она с данными? | [Интеграционный](integration-testing/index.md), слепок прода ([тестовые данные](test-data/index.md)) | MR, расписание |
| Не сломает ли моё изменение потребителя API или события? | [Контрактный](contract-testing/index.md) | MR, перед выкатом |
| Проходит ли пользователь критичный путь целиком? | [E2E](e2e-testing/index.md) | Stage |
| Выдержит ли система ожидаемую нагрузку и где предел? | [Нагрузочный](load-testing/index.md) | Расписание, перед пиком |
| Не упадёт ли парсер на произвольном вводе? | [Fuzzing](fuzzing/index.md) | Расписание |
| Изменился ли большой сгенерированный вывод? | [Snapshot](snapshot-testing/index.md) | MR |
| Проверяют ли тесты поведение или только исполняют код? | [Мутационный](mutation-testing/index.md) | MR на diff, полный ночью |
| Одинаково ли бизнес и разработка понимают правило? | [BDD](bdd/index.md) | До разработки; сценарии — в MR |
| Работает ли сценарий в проде прямо сейчас? | [Синтетическая проверка](testing-in-production/index.md) | Прод, постоянно |
| Хуже ли новая версия старой на реальном трафике? | [Канареечный анализ](testing-in-production/index.md) | Прод, при выкате |
| Можно ли верить красному конвейеру? | [Flaky-тесты](flaky-tests/index.md): доля нестабильных запусков | Основная ветка |

Чего автотесты не закрывают: удобство, полноту требований, неизвестные сценарии. Это исследовательское тестирование
и обратная связь из прода (квадранты — в [Test Strategies](test-strategies/index.md)).

## Порядок чтения

**Базовый маршрут** — для настройки тестов в сервисе с нуля:

1. [Test Strategies](test-strategies/index.md) — рамка: уровни, их цена, раскладка по конвейеру.
2. [Unit Testing](unit-testing/index.md) и [Mocking](mocking/index.md) — что считать unit и что подменять.
3. [PHP Testing](php-testing/index.md) или
   [Testing and Profiling в Go](../languages/go/testing-and-profiling/index.md) — инструменты.
4. [Integration Testing](integration-testing/index.md) и [Тестовые данные](test-data/index.md) — тесты с настоящими
   зависимостями.
5. [Flaky-тесты](flaky-tests/index.md) — прежде чем набор вырастет.

**Границы между сервисами и выкат:**

1. [Contract Testing](contract-testing/index.md)
2. [E2E Testing](e2e-testing/index.md)
3. [Load Testing](load-testing/index.md)
4. [Тестирование в проде](testing-in-production/index.md)

**Усиление набора** — когда база есть и вопрос в качестве проверок:

1. [Mutation Testing](mutation-testing/index.md)
2. [Property-Based Testing](property-based/index.md)
3. [Fuzzing](fuzzing/index.md)
4. [Snapshot Testing](snapshot-testing/index.md)

**Процесс:** [TDD](tdd/index.md), [BDD](bdd/index.md).

## Позиция раздела

- Главный показатель — defect escape rate: сколько дефектов дошло до пользователей. Каждый такой дефект
  заканчивается вопросом «на каком уровне он должен был быть пойман» и тестом на этом уровне.
- Покрытие — вторичная метрика: карта непокрытого кода. Фиксированный процент целью не ставят; качество проверок
  показывает mutation score критичных модулей.
- Скорость обратной связи — часть качества: конвейер MR держат в бюджете (до десяти минут), медленное выносят в
  расписание.
- Нестабильный тест чинят или убирают в карантин в день обнаружения: набор, которому не верят, не работает.
- Тесты проверяют поведение через публичные входы; тест, который ломается при рефакторинге без изменения поведения,
  стоит дороже, чем приносит.

## См. также

- [Пайплайн Laravel-сервиса в GitLab CI](../tools-and-setup/ci-cd/gitlab-ci/laravel-pipeline/index.md) — где и как
  тесты запускаются.
- [Static Analysis](../languages/php/static-analysis/index.md) — проверки, которые дешевле любого теста.
- [DORA-метрики](../operational-excellence/dora-metrics/index.md) — связь тестов со скоростью и надёжностью поставки.
- [Code Review](../engineering-practices/code-review/index.md) — ревью тестов и эталонов.
- [Development Methodology](../fundamentals/development-methodology/index.md) — процессы, внутри которых живут TDD и
  BDD.
