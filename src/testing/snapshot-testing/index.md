# Snapshot Testing

Snapshot-тест сравнивает вывод кода с эталоном, сохранённым в файле при первом запуске. Эталон не пишут руками:
его создаёт тест, а человек проверяет на ревью. Приём экономит время там, где вывод большой и структурированный
(JSON ответа, сгенерированный документ, SQL, письмо), и опасен тем, что обновить эталон можно одной командой, не
глядя. Тест отвечает на вопрос «изменился ли вывод»; правильный ли он — решает тот, кто принял эталон.

Сверено с документацией Pest (Snapshot Testing), README `spatie/phpunit-snapshot-assertions` и README `go-snaps`
(декабрь 2026). Код на странице не запускался.

## Где уместен

| Вывод | Подходит | Почему |
| --- | --- | --- |
| Сгенерированные документы: счёт, накладная, фид для маркетплейса, sitemap | Да | Большой текст со стабильной структурой, ручные ассерты нечитаемы |
| Письма и уведомления (HTML, текст) | Да | Важен итоговый вид целиком |
| Сгенерированный SQL, DSL-запрос к Elasticsearch | Да | Регрессия видна диффом; семантику проверяет отдельный интеграционный тест |
| Ответ API целиком | С оговорками | Фиксирует всё подряд; для совместимости с потребителями нужен [контракт](../contract-testing/index.md) |
| Вывод CLI-команд, отчёты | Да | Формат — часть поведения |
| Результат расчёта (три числа) | Нет | Обычный ассерт короче и говорит, что именно ожидалось |
| Вывод с большой долей случайного и временного | Нет | Нормализация съедает больше, чем проверяется |

Правило выбора: если ожидаемое значение умещается в несколько строк и его можно написать руками, нужен обычный
ассерт. Snapshot — для случаев, когда руками эталон не напишешь.

## PHP

### Pest

```php
<?php

declare(strict_types=1);

use App\Models\Order;
use App\Services\Invoice\InvoiceRenderer;

it('renders the invoice for a paid order', function (): void {
    $this->travelTo('2026-12-01 10:00:00');
    $order = Order::factory()->paid()->withItems(2)->create(['number' => 'CC-000123']);

    $html = app(InvoiceRenderer::class)->render($order);

    expect($html)->toMatchSnapshot();
});
```

- Первый запуск создаёт файл в `tests/.pest/snapshots`; следующие сравнивают с ним и падают при расхождении.
- `vendor/bin/pest --update-snapshots` пересоздаёт эталоны.
- Значение может быть строкой, массивом, ответом HTTP-теста.
- Изменчивые части убирают до сравнения, через `expect()->pipe('toMatchSnapshot', ...)` глобально или явной
  нормализацией в тесте.

### PHPUnit: `spatie/phpunit-snapshot-assertions`

```php
<?php

declare(strict_types=1);

namespace Tests\Feature\Feed;

use App\Models\Offer;
use App\Services\Feed\MarketplaceFeedBuilder;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Spatie\Snapshots\MatchesSnapshots;
use Tests\TestCase;

final class MarketplaceFeedTest extends TestCase
{
    use MatchesSnapshots;
    use RefreshDatabase;

    public function test_feed_contains_active_offers_in_marketplace_format(): void
    {
        $this->travelTo('2026-12-01 10:00:00');
        Offer::factory()->count(2)->sequence(
            ['sku' => 'OC-90', 'price' => 1_990_00, 'is_active' => true],
            ['sku' => 'W-712', 'price' => 2_450_00, 'is_active' => true],
        )->create();
        Offer::factory()->create(['sku' => 'HIDDEN-1', 'is_active' => false]);

        $xml = app(MarketplaceFeedBuilder::class)->build();

        $this->assertMatchesXmlSnapshot($xml);
    }
}
```

| Метод | Формат эталона |
| --- | --- |
| `assertMatchesSnapshot` | Произвольное значение, сериализация по типу |
| `assertMatchesJsonSnapshot` | JSON с форматированием |
| `assertMatchesXmlSnapshot`, `assertMatchesHtmlSnapshot` | XML и HTML |
| `assertMatchesTextSnapshot`, `assertMatchesYamlSnapshot` | Текст, YAML |
| `assertMatchesObjectSnapshot` | Объект |
| `assertMatchesFileSnapshot`, `assertMatchesFileHashSnapshot` | Файл целиком или его хеш |
| `assertMatchesImageSnapshot` | Изображение (нужен `spatie/pixelmatch-php`) |

- Эталоны лежат в каталоге `__snapshots__` рядом с тестом; путь меняется переопределением `getSnapshotDirectory()`.
- Обновление: `vendor/bin/update-snapshots` (принимает аргументы PHPUnit) или переменная `UPDATE_SNAPSHOTS=true`.
- `CREATE_SNAPSHOTS=false` запрещает создавать недостающие эталоны: тест без эталона падает. Это значение ставят в CI.
- Свой формат — реализация интерфейса `Spatie\Snapshots\Driver` (`serialize`, `extension`, `match`).
- При параллельном запуске используют переменные окружения, а не флаги `-d`.

## Go

### Golden-файлы

Идиома стандартной библиотеки: эталон лежит в `testdata`, флаг теста `-update` перезаписывает его.

```go
package feed_test

import (
	"bytes"
	"flag"
	"os"
	"path/filepath"
	"testing"

	"example.com/shop/internal/feed"
)

var update = flag.Bool("update", false, "rewrite golden files")

func TestBuildFeed(t *testing.T) {
	got, err := feed.Build(fixtureOffers())
	if err != nil {
		t.Fatalf("build feed: %v", err)
	}

	golden := filepath.Join("testdata", "feed.golden.xml")
	if *update {
		if err := os.WriteFile(golden, got, 0o644); err != nil {
			t.Fatalf("write golden: %v", err)
		}
	}

	want, err := os.ReadFile(golden)
	if err != nil {
		t.Fatalf("read golden: %v", err)
	}
	if !bytes.Equal(got, want) {
		t.Errorf("feed differs from %s; run go test -update and review the diff", golden)
	}
}
```

```shell
go test ./internal/feed/ -update
git diff -- internal/feed/testdata/
```

Зависимостей нет, эталон — обычный файл, который открывается в редакторе и подсвечивается. Для читаемого диффа в
сообщении об ошибке подключают `github.com/google/go-cmp/cmp` (`cmp.Diff(want, got)`).

### go-snaps

Библиотека `github.com/gkampitakis/go-snaps` добавляет то, чего нет в ручных golden-файлах: несколько эталонов на
тест, подстановки для изменчивых полей, чистку устаревших эталонов.

```go
package api_test

import (
	"os"
	"testing"

	"github.com/gkampitakis/go-snaps/match"
	"github.com/gkampitakis/go-snaps/snaps"
)

func TestMain(m *testing.M) {
	code := m.Run()
	snaps.Clean(m)
	os.Exit(code)
}

func TestOrderResponse(t *testing.T) {
	body := getOrderJSON(t, "/api/orders/42")

	snaps.MatchJSON(t, body, match.Any("data.id", "data.created_at"))
}
```

- Эталоны — в `__snapshots__`; обновление — `UPDATE_SNAPS=true go test ./...`, удаление устаревших —
  `UPDATE_SNAPS=clean`.
- `match.Any` заменяет значение по пути заглушкой, `match.Type[T]` проверяет только тип, `match.Custom` — своя
  проверка.
- В CI библиотека определяет окружение и падает при отсутствии эталона или расхождении, не создавая файлов.

## Изменчивые данные

Эталон сравнивается побайтно, поэтому всё недетерминированное должно быть либо зафиксировано, либо вырезано.

| Источник | Что делать |
| --- | --- |
| Текущее время | Заморозить (`travelTo`, часы как зависимость) |
| Автоинкрементные `id` | Не включать в вывод или заменять заглушкой; последовательности не откатываются с транзакцией |
| UUID, токены | `Str::createUuidsUsing()`, подменяемый генератор; в Go — `match.Any` |
| Порядок элементов | Сортировать в коде или в запросе; порядок ключей `map` в Go не определён |
| Случайные данные фабрик | Существенные для вывода поля задавать явно |
| Абсолютные пути, хосты, порты | Заменять заглушкой при нормализации |
| Форматирование чисел и дат по локали | Фиксировать локаль и часовой пояс в тесте |

Фиксация надёжнее вырезания: замороженное время проверяет и формат даты, а заглушка `<timestamp>` — нет.

## Работа с эталонами

- **Эталон коммитят и ревьюят.** Дифф эталона в MR — главный результат snapshot-теста: по нему ревьюер видит, как
  изменился вывод. Если диффы эталонов на ревью пролистывают, тесты не работают.
- **CI не создаёт и не обновляет эталоны.** Отсутствующий эталон в CI — падение (`CREATE_SNAPSHOTS=false`,
  поведение go-snaps по умолчанию). Иначе тест с забытым файлом будет зелёным всегда.
- **Обновление точечное.** `--update-snapshots` с фильтром по тесту, а не по всему набору; массовое обновление
  прячет случайные изменения среди ожидаемых.
- **Эталон маленький.** Один сценарий — один обозримый файл. Эталон на две тысячи строк никто не читает; вывод делят
  на части или проверяют фрагмент.
- **Формат читаемый.** JSON с отступами, XML с переносами, по одному элементу на строку — тогда дифф показывает
  изменение, а не «строка 1 отличается».
- **Устаревшие эталоны удаляют.** Файл от переименованного теста остаётся в репозитории навсегда, если его не
  чистить.

## Чем snapshot не является

- **Спецификацией.** Эталон фиксирует то, что код выдал в момент создания, включая ошибки. Перед первым коммитом
  эталон читают так же внимательно, как код.
- **Контрактом.** Snapshot ответа API ломается от любого изменения, в том числе обратно совместимого (новое поле), и
  ничего не говорит о том, какие поля нужны потребителям. Совместимость проверяют
  [контрактные тесты](../contract-testing/index.md) и сверка с OpenAPI.
- **Заменой точечных проверок.** Бизнес-правило («скидка не применяется к товарам продавца X») проверяют ассертом с
  названием, а не строкой где-то в середине эталона.

Отдельный вид — characterization-тесты для унаследованного кода: перед рефакторингом вывод старой реализации
фиксируют снапшотами на большом наборе входов, затем меняют код, пока снапшоты зелёные. Здесь «эталон равен текущему
поведению» — ровно то, что нужно; после рефакторинга такие тесты заменяют осмысленными.

## Типичные ошибки

- Обновление всех эталонов одной командой и коммит без чтения диффа.
- Эталон создаётся в CI, потому что его забыли закоммитить.
- Время, идентификаторы и порядок не зафиксированы: тест падает случайно, эталоны обновляют «чтобы прошло».
- Snapshot на всё подряд вместо трёх ассертов.
- Огромные эталоны, в которых изменение одной цены даёт дифф на сотню строк.
- Snapshot ответа API используется как гарантия совместимости.
- Нормализация вырезает проверяемое: в эталоне остались одни заглушки.

## Чек-лист

- Snapshot применяется к большому структурированному выводу, который нельзя разумно описать ассертами.
- Время, идентификаторы, порядок и локаль зафиксированы.
- Эталоны отформатированы для чтения и лежат рядом с тестами.
- В CI создание эталонов запрещено.
- Диффы эталонов читаются на ревью; массовые обновления идут отдельным коммитом с объяснением.
- Бизнес-правила проверены отдельными именованными тестами.

## См. также

- [Contract Testing](../contract-testing/index.md) — проверка совместимости вместо фиксации ответа.
- [Тестовые данные](../test-data/index.md) — файловые фикстуры и детерминированные фабрики.
- [Flaky-тесты](../flaky-tests/index.md) — время и порядок как причины нестабильности.
- [PHP Testing](../php-testing/index.md), [Unit Testing](../unit-testing/index.md),
  [E2E Testing](../e2e-testing/index.md).
- [Testing and Profiling в Go](../../languages/go/testing-and-profiling/index.md).

## Источники

- [Pest: Snapshot Testing](https://pestphp.com/docs/snapshot-testing)
- [spatie/phpunit-snapshot-assertions](https://github.com/spatie/phpunit-snapshot-assertions)
- [gkampitakis/go-snaps](https://github.com/gkampitakis/go-snaps)
- [google/go-cmp](https://pkg.go.dev/github.com/google/go-cmp/cmp)
- [Michael Feathers: Characterization Testing](https://michaelfeathers.silvrback.com/characterization-testing)
- [Go source: golden files in gofmt tests](https://github.com/golang/go/tree/master/src/cmd/gofmt/testdata)
