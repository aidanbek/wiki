# Go

Компилируемый статически типизированный язык от Google с акцентом на простоту, быструю компиляцию и встроенную
конкурентность. Компилируется в один бинарь без внешних зависимостей (полностью статический — при `CGO_ENABLED=0`,
иначе на Linux возможна динамическая линковка с libc) — отсюда популярность в инфраструктуре и микросервисах (Docker,
Kubernetes, Prometheus написаны на Go).

Раздел написан для разработчика, который приходит из PHP и учит Go как второй язык. Актуальная версия на декабрь
2026 — Go 1.27 (вышла в августе 2026); примеры кода на подстраницах проверены на Go 1.27.1 (`gofmt`, `go vet`,
запуск).

## Что отличает язык

- Горутины — легковесные потоки, которые рантайм мультиплексирует на потоки ОС (стартовый стек 2 КБ); каналы —
  типизированная передача данных между ними: «не общайтесь, разделяя память; разделяйте память, общаясь».
- Сборщик мусора — конкурентный mark-sweep, ориентированный на latency; с Go 1.26 по умолчанию реализация Green Tea.
- Нет классов и наследования: структуры, методы, композиция через встраивание. Generics появились в 1.18.
- Интерфейсы реализуются неявно — структурная типизация, проверяемая на этапе компиляции.
- Ошибки — возвращаемые значения (`if err != nil`), исключений нет.
- Единый тулчейн: `go build`, `go test`, `go vet`, `gofmt`, модули; стандартная библиотека (`net/http`,
  `encoding/json`, `database/sql`, `log/slog`) покрывает типовой бэкенд без фреймворков.

## Подстраницы

- [PHP → Go](php-to-go/index.md) — карта соответствий для PHP-разработчика и привычки, которые в Go вредят. С неё
  стоит начать.
- [Types and Interfaces](types-and-interfaces/index.md) — структуры и встраивание, receiver, интерфейсы, generics,
  устройство slice и map с ловушками.
- [Errors](errors/index.md) — ошибки как значения, wrapping, sentinel и типы, `panic`/`recover`, `defer`, сравнение с
  исключениями PHP.
- [Concurrency](concurrency/index.md) — горутины, каналы, `select`, `sync`, `context`, `errgroup`, паттерны, утечки
  горутин и race detector.
- [Scheduler and Memory](scheduler-and-memory/index.md) — модель G-M-P, `GOMAXPROCS` в контейнерах, стек, escape
  analysis, GC, `GOGC` и `GOMEMLIMIT`.
- [Modules and Tooling](modules-and-tooling/index.md) — `go.mod`, версии, приватные модули, раскладка проекта,
  линтеры, сборка и Dockerfile.
- [Testing and Profiling](testing-and-profiling/index.md) — пакет `testing`, фаззинг, бенчмарки и `benchstat`,
  `httptest`, `pprof` и `go tool trace`.

## Где чаще всего ошибаются

- `nil`-интерфейс с ненулевым типом: функция возвращает «ошибку», которая не равна `nil` —
  [Types and Interfaces](types-and-interfaces/index.md).
- Утечки горутин из-за забытой отмены через `context` и гонки на общей памяти — [Concurrency](concurrency/index.md).
- Aliasing при `append` и зависимость от порядка обхода map — [Types and Interfaces](types-and-interfaces/index.md).
- Проигнорированная ошибка и `panic` вместо возврата ошибки — [Errors](errors/index.md).
- Неверные `GOMAXPROCS` и `GOMEMLIMIT` в контейнере: throttling и OOM —
  [Scheduler and Memory](scheduler-and-memory/index.md).

GC и рантайм дают overhead по сравнению с Rust/C++ в задачах с жёсткими требованиями к latency; обработка ошибок через
возвращаемые значения многословна — это осознанные компромиссы языка.

## См. также

- [PHP](../php/index.md) — язык, с которым раздел сравнивает Go.
- [Concurrency](../../fundamentals/concurrency/index.md) — модели конкурентности вне привязки к языку.
- [Profiling](../../fundamentals/performance/profiling/index.md) — общие подходы к профилированию.

## Источники

- [Go 1.27 Release Notes](https://go.dev/doc/go1.27) — актуальная версия и её изменения.
- [Go 1.26 Release Notes](https://go.dev/doc/go1.26) — Green Tea GC по умолчанию.
- [Go FAQ](https://go.dev/doc/faq) — решения дизайна языка: ошибки, наследование, горутины.
