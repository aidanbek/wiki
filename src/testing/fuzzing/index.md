# Fuzzing

Фаззинг — автоматическая подача программе большого числа сгенерированных входов с целью вызвать сбой: панику,
необработанное исключение, зависание, нарушение инварианта. Он оправдан для кода, который разбирает недоверенный ввод:
парсеры файлов и запросов, декодеры сообщений, нормализаторы строк. В Go фаззинг встроен в `go test`; в PHP
штатного инструмента нет, есть сторонний PHP-Fuzzer и смежные техники.

Сверено с документацией Go 1.27 (Go Fuzzing, флаги `go test`) и README PHP-Fuzzer (декабрь 2026). Код на странице не
запускался.

## Виды

| Вид | Как получает входы | Пример |
| --- | --- | --- |
| Мутационный | Искажает имеющиеся валидные примеры (корпус) | Перестановка и замена байтов в валидной строке прайс-листа |
| Генерационный | Строит входы по описанию формата или грамматики | Запросы по схеме OpenAPI |
| Coverage-guided | Мутирует корпус и оставляет входы, давшие новое покрытие кода | `go test -fuzz`, libFuzzer, AFL++, PHP-Fuzzer |

Coverage-guided фаззер за минуты доходит до веток, в которые случайный ввод не попадает за часы: каждый «интересный»
вход становится основой для следующих мутаций. Отличие от [property-based тестирования](../property-based/index.md) —
в источнике входов (байты и покрытие против структурных генераторов) и в длительности (миллионы итераций против
сотен); проверяемое утверждение устроено одинаково.

## Оракул: что считать ошибкой

Фаззер сам замечает только панику, зависание и аварийный выход. Логическую ошибку он увидит, если её сформулировать
проверкой внутри цели:

| Оракул | Проверка |
| --- | --- |
| Не падает | Для любого входа — результат или объявленная ошибка |
| Round-trip | `Parse(Format(Parse(x))) == Parse(x)` |
| Идемпотентность | `Normalize(Normalize(x)) == Normalize(x)` |
| Дифференциальный | Новая реализация совпадает со старой или с библиотечной |
| Инвариант результата | Валидный UTF-8, длина в пределах, сумма неотрицательна |
| Согласованность | Если валидатор принял вход, парсер обязан его разобрать |

## Go: `go test -fuzz`

### Устройство fuzz-теста

```go
package pricelist_test

import (
	"errors"
	"testing"
	"unicode/utf8"

	"example.com/shop/internal/pricelist"
)

func FuzzParseLine(f *testing.F) {
	f.Add("OC-90;Фильтр масляный;MANN;1990.00;12")
	f.Add("﻿W 712/75;Filter;;0,5;0")
	f.Add(";;;;")
	f.Add("")

	f.Fuzz(func(t *testing.T, raw string) {
		line, err := pricelist.ParseLine(raw)
		if err != nil {
			var invalid *pricelist.InvalidLineError
			if !errors.As(err, &invalid) {
				t.Fatalf("unexpected error type %T: %v", err, err)
			}
			return
		}

		if line.PriceMinor < 0 {
			t.Fatalf("negative price %d for %q", line.PriceMinor, raw)
		}
		if !utf8.ValidString(line.Title) {
			t.Fatalf("title is not valid UTF-8 for %q", raw)
		}

		again, err := pricelist.ParseLine(line.Format())
		if err != nil {
			t.Fatalf("formatted line does not parse: %v", err)
		}
		if again != line {
			t.Fatalf("round-trip mismatch: %+v != %+v", again, line)
		}
	})
}
```

Требования к fuzz-тесту:

- имя `FuzzXxx`, единственный параметр `*testing.F`, файл `*_test.go`;
- ровно один вызов `f.Fuzz` на тест; его функция принимает `*testing.T` и аргументы фаззинга;
- типы аргументов — только `string`, `[]byte`, `bool`, целые (`int`…`int64`, `uint`…`uint64`, `rune`, `byte`),
  `float32`, `float64`;
- цель быстрая и детерминированная, без глобального состояния, сохраняемого между вызовами;
- каждый `f.Add` совпадает с аргументами цели по типам и порядку.

### Корпус

| Корпус | Где лежит | Когда используется |
| --- | --- | --- |
| Seed: `f.Add(...)` | В коде теста | Всегда, в том числе при обычном `go test` |
| Seed: файлы | `testdata/fuzz/FuzzParseLine/` | Всегда; сюда же фаззер пишет найденные падения |
| Сгенерированный | `$GOCACHE/fuzz` | Только во время фаззинга |

Файл корпуса — текст с версией в первой строке и по одному значению на аргумент:

```text
go test fuzz v1
string("OC-90;\xff;MANN;1e309;12")
```

Хороший seed-корпус — реальные входы: по одной строке на каждую известную особенность формата (BOM, разные
разделители, кавычки, экспоненциальная запись числа, пустые поля). Бинарные файлы в формат корпуса переводит
`file2fuzz` из `golang.org/x/tools/cmd/file2fuzz`.

### Запуск

```shell
go test ./internal/pricelist/
go test -run '^$' -fuzz '^FuzzParseLine$' -fuzztime 60s ./internal/pricelist/
go test -run '^$' -fuzz '^FuzzParseLine$' -fuzztime 1000000x -parallel 4 ./internal/pricelist/
go test -run 'FuzzParseLine/8f3a2c1d9e0b' ./internal/pricelist/
```

- Без `-fuzz` fuzz-тест прогоняет только seed-корпус, как обычный тест. Это и есть регрессионная защита: найденные
  падения лежат в `testdata/fuzz` и выполняются при каждом `go test`.
- `-fuzz` принимает регулярное выражение, которому должен соответствовать ровно один fuzz-тест ровно одного пакета.
  Несколько целей — несколько запусков.
- `-fuzztime` — длительность (`60s`) или число итераций (`1000000x`); по умолчанию фаззинг идёт, пока не найдёт
  падение.
- `-parallel` при фаззинге задаёт число процессов-воркеров (по умолчанию `GOMAXPROCS`).
- `-fuzzminimizetime` ограничивает минимизацию найденного входа (по умолчанию 60 секунд на попытку, `0` отключает).
- Инструментирование покрытия работает на AMD64 и ARM64; на других платформах корпус содержательно не растёт.

Строка прогресса:

```text
fuzz: elapsed: 3s, execs: 325017 (108336/sec), new interesting: 11 (total: 202)
```

`execs` — число выполненных входов и скорость; `new interesting` — входы, давшие новое покрытие за этот запуск, в
скобках размер корпуса. Пока `new interesting` растёт, фаззер находит новые пути; если счётчик стоит, а скорость мала,
цель слишком медленная или упёрлась в проверку, которую мутации не проходят (контрольная сумма, сложный заголовок).

### Падение

Ошибкой считаются: паника, вызов `t.Fail`/`t.Error`/`t.Fatal`, аварийный выход (`os.Exit`, переполнение стека) и
выполнение одного входа дольше лимита (сейчас одна секунда — так находятся зависания и квадратичные алгоритмы).
Фаззер минимизирует вход, пишет его в `testdata/fuzz/FuzzParseLine/<hash>` и печатает команду для повтора.
Дальнейшие действия:

1. Запустить `go test -run 'FuzzParseLine/<hash>'` и убедиться, что падение воспроизводится.
2. Исправить код.
3. Закоммитить файл из `testdata/fuzz` вместе с исправлением.

### Структурированный вход

Цель принимает только примитивы. Для составных входов есть три приёма:

- несколько аргументов: `f.Fuzz(func(t *testing.T, sku string, qty int, price int64) { ... })`;
- декодирование: `[]byte` разбирается в структуру (JSON, protobuf), невалидное отбрасывается через `t.Skip()`;
- генератор поверх байтов: `rapid.MakeFuzz(property)` превращает property-тест в fuzz-цель, сохраняя структурные
  генераторы и добавляя наведение по покрытию.

### В CI

Обычный джоб тестов уже выполняет seed-корпус и все ранее найденные падения — отдельной настройки не нужно. Сам
фаззинг выносят в расписание: он не детерминирован по времени и не должен блокировать MR.

```yaml
fuzz:nightly:
  stage: test
  rules:
    - if: $CI_PIPELINE_SOURCE == "schedule" && $FUZZ == "1"
  variables:
    GOCACHE: $CI_PROJECT_DIR/.cache/go-build
    FUZZTIME: 10m
  cache:
    key: fuzz-corpus
    paths:
      - .cache/go-build/fuzz/
  script:
    - |
      for pkg in $(go list ./...); do
        for target in $(go test -list '^Fuzz' "$pkg" | grep '^Fuzz' || true); do
          go test -run '^$' -fuzz "^${target}\$" -fuzztime "$FUZZTIME" "$pkg"
        done
      done
  artifacts:
    when: on_failure
    paths:
      - "**/testdata/fuzz/"
    expire_in: 30 days
```

- Сгенерированный корпус (`$GOCACHE/fuzz`) сохраняется в кэше между запусками: каждый ночной прогон продолжает с
  достигнутого покрытия, а не начинает заново.
- При падении артефактом уходит каталог `testdata/fuzz` с минимальным входом; его переносят в репозиторий вместе с
  исправлением.
- Бюджет времени делят между целями; приоритет — коду на границе доверия.
- В MR допустим короткий прогон (`-fuzztime 30s`) только для целей изменённых пакетов.

## PHP

В PHP и его стандартных инструментах тестирования фаззинга нет. Варианты:

| Способ | Что это | Когда брать |
| --- | --- | --- |
| PHP-Fuzzer (`nikic/php-fuzzer`) | Coverage-guided фаззер для библиотек на PHP, по образцу libFuzzer; автор называет его экспериментальным | Парсеры и декодеры на чистом PHP |
| Property-based (Eris) | Структурные генераторы и shrinking в PHPUnit | Доменная логика, расчёты |
| Фаззинг HTTP API по схеме | Генерация запросов по OpenAPI и проверка ответов на 5xx и несоответствие схеме | Валидация входа эндпоинтов |
| Data provider с «плохими» строками | Перечень известных проблемных входов | Минимум, который есть у всех |

Цель для PHP-Fuzzer — файл, получающий объект `$config`:

```php
<?php

declare(strict_types=1);

use App\PriceList\InvalidLine;
use App\PriceList\LineParser;

/** @var PhpFuzzer\Config $config */

require __DIR__ . '/../../vendor/autoload.php';

$parser = new LineParser();

$config->setTarget(function (string $input) use ($parser): void {
    try {
        $line = $parser->parse($input);
    } catch (InvalidLine) {
        return;
    } catch (Exception $e) {
        throw new Error('Unexpected exception: ' . $e::class, previous: $e);
    }

    if ($line->priceMinor < 0) {
        throw new Error('Negative price');
    }
});

$config->setMaxLen(2048);
```

```shell
php-fuzzer fuzz tests/Fuzz/price_line.php tests/Fuzz/corpus/price_line/
php-fuzzer minimize-crash tests/Fuzz/price_line.php crash-HASH.txt
php-fuzzer run-single tests/Fuzz/price_line.php minimized-HASH.txt
php-fuzzer report-coverage tests/Fuzz/price_line.php tests/Fuzz/corpus/price_line/ build/fuzz-coverage/
```

- Ошибкой PHP-Fuzzer считает неперехваченный `Error` (в том числе `TypeError`, обращение к методу на `null`),
  предупреждения и нотисы (они превращаются в `Error`) и таймаут (по умолчанию 3 секунды). Обычные `Exception`
  игнорируются, поэтому в примере неожиданное исключение явно превращено в `Error`, а нарушение инварианта
  сигнализируется так же.
- Рекомендуемая установка — phar с GitHub: зависимость фаззера от PHP-Parser не конфликтует с версией в проекте.
- `addDictionary()` подключает словарь токенов формата (разделители, ключевые слова) — ускоряет проход через
  синтаксические проверки.
- Скорость на порядки ниже, чем у Go: инструментирование делается переписыванием кода при загрузке. Цель должна быть
  чистой функцией без контейнера Laravel и базы.

Для большинства Laravel-сервисов разумный набор такой: property-based тесты на доменную логику, data provider с
проблемными строками на каждый парсер и ночной PHP-Fuzzer на один-два разборщика внешних файлов.

## Где применять в backend-сервисе

| Код | Что проверять |
| --- | --- |
| Разбор прайс-листов, CSV/XLSX, XML-выгрузок | Не падает; не зависает; числа и кодировки в допустимых пределах |
| Нормализация артикулов, телефонов, поисковых запросов | Идемпотентность, валидный UTF-8, ограничение длины |
| Декодирование сообщений шины и вебхуков | Невалидное сообщение даёт объявленную ошибку, а не панику или `TypeError` |
| Построение запросов к поиску из пользовательского ввода | Результат всегда синтаксически корректен |
| Курсоры пагинации, подписи, токены | Round-trip; подделанный вход отклоняется |
| Регулярные выражения над пользовательским вводом | Время выполнения ограничено (катастрофический возврат) |

## Типичные ошибки

- Цель без проверок: находится только паника, логические ошибки проходят.
- Найденный вход исправили и не закоммитили в `testdata/fuzz`.
- Фаззинг в блокирующем джобе MR: время непредсказуемо, джоб отключают.
- Сгенерированный корпус не сохраняется между запусками: каждый прогон тратит время на уже пройденное.
- Цель ходит в базу или сеть: сотни выполнений в секунду вместо сотен тысяч.
- Цель недетерминирована (время, случайность, глобальный кэш): падение не воспроизводится.
- Пустой seed-корпус для формата со сложной структурой: фаззер долго не проходит дальше первой проверки.

## Чек-лист

- Для каждого разборщика недоверенного ввода есть fuzz-цель с оракулом сильнее, чем «не падает».
- Seed-корпус собран из реальных входов и известных особенностей формата.
- Найденные падения лежат в репозитории и выполняются обычным `go test`.
- Фаззинг идёт по расписанию, корпус кэшируется, при падении вход сохраняется артефактом.
- Цели чистые, быстрые и детерминированные.
- В PHP парсеры покрыты как минимум набором проблемных входов и property-тестами.

## См. также

- [Property-Based Testing](../property-based/index.md) — структурные генераторы и shrinking.
- [Testing and Profiling в Go](../../languages/go/testing-and-profiling/index.md) — fuzz-тест в одном файле с
  table-driven тестом и бенчмарком.
- [Mutation Testing](../mutation-testing/index.md), [Unit Testing](../unit-testing/index.md).
- [Application Security](../../security/application-security/index.md) — валидация недоверенного ввода.
- [GitLab CI: кэш и артефакты](../../tools-and-setup/ci-cd/gitlab-ci/cache-and-artifacts/index.md).

## Источники

- [Go Fuzzing](https://go.dev/doc/security/fuzz/)
- [Tutorial: Getting started with fuzzing](https://go.dev/doc/tutorial/fuzz)
- [Go: cmd/go — Testing flags](https://pkg.go.dev/cmd/go#hdr-Testing_flags)
- [Go: testing.F](https://pkg.go.dev/testing#F)
- [nikic/PHP-Fuzzer](https://github.com/nikic/PHP-Fuzzer)
- [pgregory.net/rapid: MakeFuzz](https://pkg.go.dev/pgregory.net/rapid#MakeFuzz)
- [OSS-Fuzz](https://google.github.io/oss-fuzz/)
