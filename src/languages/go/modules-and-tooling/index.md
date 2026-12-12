# Modules and Tooling

Зависимости, раскладка проекта, статический анализ и сборка. В Go всё это делает один бинарь `go`, без отдельного
пакетного менеджера, сборщика и автозагрузчика. Команды и вывод проверены на Go 1.27.1 и golangci-lint 2.15.0.

## go.mod и go.sum

Модуль — дерево пакетов с файлом `go.mod` в корне. Путь модуля — одновременно его имя и адрес репозитория.

```text
module example.com/shop

go 1.27.1

tool golang.org/x/tools/cmd/stringer

require (
	github.com/jackc/pgx/v5 v5.7.0
	golang.org/x/sync v0.25.0
)

require golang.org/x/text v0.31.0 // indirect

replace example.com/shared => ../shared
```

- `go` — минимальная версия языка и тулчейна. С Go 1.21 это жёсткое требование: более старый тулчейн откажется
  собирать модуль (или скачает нужный, см. `GOTOOLCHAIN`). От этой строки зависит и поведение: per-iteration
  переменные цикла включаются с `go 1.22`, учёт cgroup в `GOMAXPROCS` — с `go 1.25`.
- `require` — зависимости с точными версиями; `// indirect` — транзитивные.
- `tool` (Go 1.24) — исполняемые зависимости проекта: генераторы, линтеры. Добавляются командой
  `go get -tool golang.org/x/tools/cmd/stringer`, запускаются как `go tool stringer`. Заменяет старый приём с файлом
  `tools.go` и blank-импортами.
- `replace` и `exclude` действуют только в `go.mod` главного модуля; в зависимостях они игнорируются.
- `retract` — отозвать опубликованную версию; `ignore` (Go 1.25) — каталоги, которые `go` не должен обходить
  по `./...` (например `node_modules`).

`go.sum` — хэши (SHA-256, префикс `h1:`) содержимого каждого модуля и его `go.mod`. Это не lock-файл: версии
определяет `go.mod`, а `go.sum` гарантирует, что под версией лежит тот же код. При первой загрузке хэш сверяется с
публичной checksum database (`GOSUMDB`, по умолчанию `sum.golang.org`); расхождение — ошибка безопасности. Оба файла
коммитят.

Выбор версий — Minimal Version Selection: для каждого модуля берётся максимальная из версий, которые явно требуют
`go.mod` в графе, а не «последняя доступная». Сборка воспроизводима без lock-файла, а зависимости не обновляются
сами: новая версия появится только после `go get`.

Повседневные команды:

```bash
go mod init example.com/shop
go get github.com/jackc/pgx/v5@v5.7.0
go get -u ./...
go mod tidy
go list -m all
go mod why -m golang.org/x/mod
go mod verify
```

`go mod tidy` добавляет недостающие и убирает неиспользуемые требования — его запускают перед коммитом, а в CI
проверяют, что после него нет диффа. `go mod why -m` отвечает на вопрос «кто притащил этот модуль».

## Версии и major-суффиксы

Версии — теги вида `vMAJOR.MINOR.PATCH`. Правило import compatibility: несовместимая версия — это другой путь
модуля. С `v2` путь обязан заканчиваться на `/vN`:

```text
module github.com/jackc/pgx/v5
```

и импортируется как `github.com/jackc/pgx/v5`. Разные major-версии — разные модули, они могут одновременно жить в
одной сборке. Для `v0` и `v1` суффикса нет; `v0` не обещает совместимости.

Коммит без тега получает псевдоверсию: `v0.0.0-20261116191925-e77a43154acb` (время коммита в UTC и 12 символов хэша).

Следствие для автора библиотеки: сломать API — значит поменять путь модуля и заставить всех править импорты. Поэтому
в экосистеме Go совместимость ломают редко.

## replace, workspaces, vendoring

Три способа подменить источник зависимости — для разных задач:

- **`replace`** в `go.mod` — форк с исправлением или временная подмена. Локальный путь (`=> ../shared`) в
  закоммиченном `go.mod` ломает сборку у всех, у кого этого каталога нет, включая CI.
- **Workspace** (`go.work`, Go 1.18) — одновременная работа над несколькими модулями без правки их `go.mod`:

  ```bash
  go work init ./shop ./shared
  go work use ./billing
  ```

  ```text
  go 1.27.1

  use (
  	./shop
  	./shared
  )
  ```

  Модули из `use` становятся главными и видят локальный код друг друга. `go.work` обычно не коммитят (это локальная
  настройка разработчика); `GOWORK=off` отключает его, чтобы проверить сборку «как в CI».
- **Vendoring** — `go mod vendor` копирует зависимости в `vendor/`. Если каталог есть и версия `go` в `go.mod` не ниже
  1.14, сборка по умолчанию идёт из него (`-mod=vendor`) и сеть не нужна. Нужен при закрытом контуре сборки или
  требовании ревью кода зависимостей; в остальных случаях достаточно прокси модулей и `go.sum`.

## Приватные модули

По умолчанию `GOPROXY=https://proxy.golang.org,direct` и `GOSUMDB=sum.golang.org`: команда `go` идёт за модулем в
публичный прокси и сверяет хэш с публичной базой. Для приватного репозитория это означает утечку пути модуля наружу и
ошибку загрузки. Решение — `GOPRIVATE`: список glob-шаблонов через запятую, которые сопоставляются с префиксом
пути модуля:

```bash
go env -w GOPRIVATE='gitlab.example.com,*.corp.example.com'
```

Для подходящих модулей `go` ходит напрямую в VCS и не обращается к checksum database (`GONOPROXY` и `GONOSUMDB` по
умолчанию равны `GOPRIVATE`). Доступ к репозиторию — обычными средствами git:

```text
[url "ssh://git@gitlab.example.com/"]
	insteadOf = https://gitlab.example.com/
```

или логин с токеном в `~/.netrc`. С Go 1.24 есть `GOAUTH` (`go help goauth`) — в том числе с выдачей учётных данных
внешней командой. Если в компании есть свой прокси модулей, он указывается первым в `GOPROXY`, а в `GONOSUMDB`
остаются приватные префиксы.

## Раскладка проекта

Официальная рекомендация (go.dev, «Organizing a Go module») короткая:

```text
shop/
  go.mod
  cmd/
    api/main.go
    worker/main.go
  internal/
    order/
    payment/
    platform/postgres/
```

- `cmd/<имя>/main.go` — по каталогу на бинарь. `main` тонкий: читает конфигурацию, собирает зависимости, запускает.
- `internal/` — единственный каталог с особым смыслом для компилятора: пакеты внутри него нельзя импортировать из-за
  пределов родительского каталога. Для сервиса рекомендация — держать в `internal/` всё: сервис ничего не экспортирует
  и волен менять внутренние API.
- Маленькой библиотеке или утилите хватает файлов в корне рядом с `go.mod`.

Что является мифом:

- **«Стандартная раскладка» из репозитория `golang-standards/project-layout`.** Это не стандарт и не рекомендация
  команды Go; официальная документация её не упоминает, как и каталог `pkg/`. `pkg/` имеет смысл только как явное
  «это можно импортировать снаружи» в репозитории, где есть и библиотека, и сервисы.
- **Пакеты `models`, `controllers`, `services`, `utils`, `helpers`.** Раскладка по техническим слоям, перенесённая из
  MVC-фреймворков, в Go порождает циклические импорты (компилятор их запрещает) и пакеты-свалки. Пакет называют по
  тому, что он даёт (`order`, `payment`, `postgres`), а имя пакета — часть имени при вызове: `order.Service`, а не
  `services.OrderService`.
- **Один тип — один файл, каталог на каждый класс.** Единица инкапсуляции — пакет, а не файл: неэкспортируемые имена
  видны во всём пакете. Пакет из пяти–пятнадцати файлов — норма.

Пакет — это каталог; вложенность каталогов не даёт вложенной видимости (кроме `internal`). Цикл импортов — сигнал, что
граница проведена неверно: общий тип выносят в третий пакет либо разрывают зависимость интерфейсом на стороне
потребителя.

## Форматирование и статический анализ

- `gofmt` — единственный стиль форматирования, без настроек. `gofmt -l .` печатает файлы, которые отформатированы не
  так (для CI), `gofmt -w .` исправляет. `goimports` дополнительно расставляет импорты.
- `go vet` — анализаторы из поставки Go, ловят ошибки, а не стиль: неверные глаголы `Printf`, копирование мьютекса,
  потерянный `cancel`, неверные сигнатуры тестов. Часть анализаторов `go test` запускает сам.
- `go fix` — с Go 1.26 переписан: применяет «модернизаторы», которые обновляют код под актуальные идиомы и API.
- `staticcheck` — самый известный сторонний анализатор (неиспользуемый код, устаревшие API, подозрительные
  конструкции). Отдельно его ставят редко: он входит в golangci-lint.
- `golangci-lint` — запускалка, объединяющая десятки линтеров с одним конфигом и кэшем. В версии 2 формат конфига
  изменился (обязательная строка `version: "2"`), а набор по умолчанию (`default: standard`) в 2.15.0 — это `errcheck`,
  `govet`, `ineffassign`, `staticcheck`, `unused`.

Конфиг `.golangci.yml`, проверенный командой `golangci-lint config verify`:

```yaml
version: "2"
run:
  timeout: 5m
linters:
  default: standard
  enable:
    - bodyclose
    - errorlint
    - gocritic
    - gosec
    - nilerr
    - sqlclosecheck
    - unconvert
  exclusions:
    generated: lax
    rules:
      - path: _test\.go
        linters:
          - gosec
formatters:
  enable:
    - gofmt
    - goimports
```

```bash
golangci-lint run ./...
golangci-lint fmt
```

Начинать стоит с `standard` и добавлять линтеры по одному: `default: all` на существующем коде даёт сотни замечаний о
вкусе, которые никто не будет чинить. Минимум для CI: `gofmt -l`, `go vet ./...`, `golangci-lint run`,
`go test -race ./...`.

## Сборка

`go build` даёт один исполняемый файл. Что стоит знать:

- **`CGO_ENABLED`.** При `CGO_ENABLED=1` (по умолчанию при нативной сборке, если есть компилятор C) пакеты `net` и
  `os/user` используют системные библиотеки, и бинарь динамически зависит от libc. `CGO_ENABLED=0` даёт полностью
  статический бинарь, который работает в пустом образе. Проверка на программе, вызывающей `net.LookupHost`:

  ```text
  $ go build -o api ./cmd/api && ldd api
  	linux-vdso.so.1
  	libresolv.so.2 => /usr/lib/libresolv.so.2
  	libc.so.6 => /usr/lib/libc.so.6
  $ CGO_ENABLED=0 go build -o api ./cmd/api && ldd api
  	not a dynamic executable
  ```

  cgo выключают, если не нужны C-библиотеки. Оставить придётся для `-race` и драйверов на C (например
  `mattn/go-sqlite3`).
- **Кросс-компиляция** — переменными окружения, без тулчейна целевой платформы:
  `GOOS=linux GOARCH=arm64 go build ./cmd/api`. Список пар — `go tool dist list`. При кросс-сборке cgo по умолчанию
  выключен.
- **`-ldflags`.** `-s -w` убирает таблицу символов и DWARF (в проверке бинарь уменьшился с 3,4 до 2,2 МБ; стеки паник
  и pprof продолжают работать, перестаёт работать отладчик). `-X importpath.name=value` задаёт значение строковой
  переменной при линковке — так прошивают версию:

  ```bash
  go build -trimpath -ldflags="-s -w -X main.version=1.4.2" -o api ./cmd/api
  ```

  Переменная должна быть объявлена как `var version = "dev"` (строка, не константа).
- **`-trimpath`** убирает из бинаря абсолютные пути сборочной машины — для воспроизводимых сборок.
- **Информация о сборке** встраивается автоматически: `go version -m ./api` показывает версию Go, модули и флаги
  сборки, а при сборке из git-репозитория — ревизию и признак незакоммиченных изменений (`-buildvcs`).

## Минимальный многостадийный Dockerfile

```dockerfile
FROM golang:1.27 AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/api ./cmd/api

FROM gcr.io/distroless/static-debian13:nonroot
COPY --from=build /out/api /api
ENTRYPOINT ["/api"]
```

- `go.mod` и `go.sum` копируются отдельно и раньше исходников: слой с `go mod download` переиспользуется, пока
  зависимости не менялись.
- Финальный образ — `distroless/static` (около 2 МиБ): в нём нет ни оболочки, ни пакетного менеджера. Статический
  бинарь при `CGO_ENABLED=0` больше ничего не требует. Тег `nonroot` запускает процесс не от root.
- С cgo бинарь динамически слинкован с libc, и пустой образ не подойдёт: в финальном образе должна быть та же libc,
  что и в сборочном. Бинарь, собранный в `golang:1.27-alpine` (musl), не запустится в образе с glibc.
- На декабрь 2026 тег `golang:1.27` указывает на образ на базе Debian trixie. Alpine-вариант на Docker Hub помечен
  как экспериментальный и официально проектом Go не поддерживается.
- В Kubernetes на Go 1.25+ `GOMAXPROCS` подстроится под CPU limit сам, `GOMEMLIMIT` задают в манифесте — см.
  [Scheduler and Memory](../scheduler-and-memory/index.md).

Dockerfile проверен только линтером `docker build --check`; полная сборка образа не запускалась.

## См. также

- [PHP → Go](../php-to-go/index.md) — соответствия с Composer и автозагрузкой.
- [Testing and Profiling](../testing-and-profiling/index.md) — `go test` и профилирование.
- [Docker](../../../infrastructure/containerization/docker/index.md) — образы и слои в общем виде.
- [GitLab CI](../../../tools-and-setup/ci-cd/gitlab-ci/index.md) — куда встраивать проверки.

## Источники

- [Go Modules Reference](https://go.dev/ref/mod) — директивы `go.mod`, MVS, `go.sum`, прокси, приватные модули,
  vendoring, workspaces.
- [Organizing a Go module](https://go.dev/doc/modules/layout) — официальные раскладки.
- [Go 1.24 Release Notes](https://go.dev/doc/go1.24) — директива `tool`, `GOAUTH`.
- [Go 1.25 Release Notes](https://go.dev/doc/go1.25) и [Go 1.26 Release Notes](https://go.dev/doc/go1.26) — `ignore`,
  новый `go fix`.
- [golangci-lint: Configuration File](https://golangci-lint.run/docs/configuration/file/) — формат конфига v2.
- [Distroless images](https://github.com/GoogleContainerTools/distroless/blob/main/README.md) — образ `static` и пример
  Dockerfile для Go.
- [golang — Docker Official Image](https://hub.docker.com/_/golang) — теги и предупреждение об Alpine.
