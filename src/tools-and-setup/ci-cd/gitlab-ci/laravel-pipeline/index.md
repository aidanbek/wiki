# Пайплайн Laravel-сервиса и Composer-пакета

Цельные примеры `.gitlab-ci.yml`: сервис на Laravel, который собирается в Docker-образ и выкатывается в Kubernetes,
и Composer-пакет из отдельного репозитория. Дальше — где такой пайплайн теряет время и как его отлаживать.
Конфигурации сверены с документацией GitLab 19.6 и проверены на синтаксис YAML; на живом инстансе они не
запускались — перед использованием прогони их через CI Lint своего проекта.

## Сервис: от lint до production

Допущения: CI-образ `php-ci` содержит PHP с нужными расширениями, PCOV и Composer; раннеры — Docker- или
Kubernetes-executor без privileged; кластеры подключены через GitLab agent; чарт лежит в `deploy/chart`.

```yaml
stages:
  - prepare
  - check
  - test
  - build
  - deploy

workflow:
  auto_cancel:
    on_new_commit: interruptible
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
      auto_cancel:
        on_new_commit: none

default:
  image: registry.example.com/platform/php-ci:8.4
  interruptible: true
  retry:
    max: 2
    when:
      - runner_system_failure
      - api_failure
      - scheduler_failure

variables:
  COMPOSER_CACHE_DIR: $CI_PROJECT_DIR/.composer-cache
  FF_USE_FASTZIP: "true"
  CACHE_COMPRESSION_LEVEL: fastest
  GIT_DEPTH: "20"

.vendor_cache:
  cache:
    - key:
        files:
          - composer.lock
        prefix: vendor
      paths:
        - vendor/
      policy: pull

.php:
  extends: .vendor_cache
  timeout: 15 minutes
  before_script:
    - composer install --no-interaction --prefer-dist --no-progress

vendor:
  stage: prepare
  timeout: 10 minutes
  cache:
    - key:
        files:
          - composer.lock
        prefix: vendor
      paths:
        - vendor/
      policy: pull-push
    - key: composer-downloads
      paths:
        - .composer-cache/
      policy: pull-push
  script:
    - composer validate --strict
    - composer install --no-interaction --prefer-dist --no-progress

cs:
  stage: check
  extends: .php
  script:
    - vendor/bin/php-cs-fixer check --diff --show-progress=none

phpstan:
  stage: check
  extends: .php
  cache:
    - key:
        files:
          - composer.lock
        prefix: vendor
      paths:
        - vendor/
      policy: pull
    - key: phpstan-$CI_COMMIT_REF_SLUG
      fallback_keys:
        - phpstan-$CI_DEFAULT_BRANCH
      paths:
        - var/phpstan/
      when: always
  script:
    - vendor/bin/phpstan analyse --no-progress --memory-limit=1G

audit:
  stage: check
  extends: .php
  script:
    - composer audit --locked

tests:
  stage: test
  extends: .php
  needs:
    - vendor
  services:
    - name: postgres:18-alpine
      alias: postgres
      command: ["postgres", "-c", "fsync=off", "-c", "full_page_writes=off"]
    - name: redis:8-alpine
      alias: redis
  variables:
    POSTGRES_DB: app_test
    POSTGRES_USER: app
    POSTGRES_PASSWORD: secret
    APP_ENV: testing
    APP_KEY: base64:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
    DB_CONNECTION: pgsql
    DB_HOST: postgres
    DB_DATABASE: app_test
    DB_USERNAME: app
    DB_PASSWORD: secret
    REDIS_HOST: redis
    CACHE_STORE: redis
    QUEUE_CONNECTION: sync
  script:
    - until pg_isready -h postgres -U app; do sleep 1; done
    - >
      vendor/bin/phpunit
      --log-junit reports/junit.xml
      --coverage-cobertura reports/cobertura.xml
      --coverage-text --colors=never
  coverage: '/^\s*Lines:\s*\d+\.\d+\%/'
  artifacts:
    when: always
    expire_in: 1 week
    reports:
      junit: reports/junit.xml
      coverage_report:
        coverage_format: cobertura
        path: reports/cobertura.xml

build_image:
  stage: build
  image:
    name: moby/buildkit:rootless
    entrypoint: [""]
  needs:
    - job: cs
      artifacts: false
    - job: phpstan
      artifacts: false
    - job: audit
      artifacts: false
    - job: tests
      artifacts: false
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  timeout: 20 minutes
  variables:
    BUILDKITD_FLAGS: --oci-worker-no-process-sandbox
    CACHE_IMAGE: $CI_REGISTRY_IMAGE/cache
  before_script:
    - mkdir -p ~/.docker
    - AUTH=$(printf '%s:%s' "$CI_REGISTRY_USER" "$CI_REGISTRY_PASSWORD" | base64 | tr -d '\n')
    - printf '{"auths":{"%s":{"auth":"%s"}}}' "$CI_REGISTRY" "$AUTH" > ~/.docker/config.json
  script:
    - >
      buildctl-daemonless.sh build
      --frontend dockerfile.v0
      --local context=.
      --local dockerfile=.
      --opt build-arg:APP_VERSION=$CI_COMMIT_SHORT_SHA
      --import-cache type=registry,ref=$CACHE_IMAGE
      --export-cache type=registry,ref=$CACHE_IMAGE,mode=max
      --output type=image,name=$CI_REGISTRY_IMAGE:$CI_COMMIT_SHA,push=true
      --metadata-file metadata.json
    - ./ci/image-digest.sh metadata.json > build.env
  artifacts:
    expire_in: 30 days
    reports:
      dotenv: build.env

.deploy:
  stage: deploy
  image: registry.example.com/platform/helm:4
  interruptible: false
  retry: 0
  timeout: 15 minutes
  script:
    - >
      helm upgrade --install api ./deploy/chart
      --kube-context "$KUBE_CONTEXT"
      --namespace "$KUBE_NAMESPACE"
      --values "deploy/values/$CI_ENVIRONMENT_NAME.yaml"
      --set image.repository="$CI_REGISTRY_IMAGE"
      --set image.digest="$IMAGE_DIGEST"
      --wait --timeout 10m --rollback-on-failure

deploy_staging:
  extends: .deploy
  needs:
    - job: build_image
      artifacts: true
  variables:
    KUBE_CONTEXT: platform/k8s-agents:staging
    KUBE_NAMESPACE: shop-staging
  environment:
    name: staging
    url: https://staging.example.com
    deployment_tier: staging
  resource_group: staging
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH

deploy_production:
  extends: .deploy
  needs:
    - job: build_image
      artifacts: true
    - job: deploy_staging
      artifacts: false
  variables:
    KUBE_CONTEXT: platform/k8s-agents:production
    KUBE_NAMESPACE: shop-production
  environment:
    name: production
    url: https://example.com
    deployment_tier: production
  resource_group: production
  manual_confirmation: "Выкатить $CI_COMMIT_SHORT_SHA в production?"
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
      when: manual
```

Что здесь решено и почему:

- **workflow.** Пайплайны только для MR и default-ветки — дублей нет. В MR новый push отменяет прерываемые
  джобы предыдущего пайплайна; на default-ветке отмена выключена, чтобы каждый merge доходил до stage.
- **Кэш.** Джоб `vendor` — единственный, кто заливает `vendor/` (ключ от `composer.lock`) и кэш загрузок Composer.
  Остальные только читают и всё равно выполняют `composer install`: при попадании это секунды, при промахе
  (другой раннер, очищенный кэш) джоб не падает. PHPStan хранит свой result cache по ветке с fallback на
  default-ветку; `tmpDir: var/phpstan` задаётся в `phpstan.neon`. `cache` — массив, при `extends` он заменяется
  целиком, поэтому кэш `vendor/` в джобе повторён.
- **Проверки.** `cs`, `phpstan`, `audit` идут параллельно в одной стадии; `tests` через `needs` стартует сразу
  после `vendor`, не дожидаясь их. `composer audit --locked` проверяет зависимости из lock-файла по базе
  уязвимостей — блокирующий, потому что известная уязвимость в зависимости — причина не выкатывать. Чтобы узнавать
  о новых уязвимостях без коммитов, тот же джоб ставят в scheduled-пайплайн.
- **Тесты.** PostgreSQL и Redis — сервисы джоба; `fsync=off` ускоряет миграции и вставки, данные всё равно живут
  один джоб. Цикл `pg_isready` закрывает гонку старта. Отчёты `junit` и `cobertura` загружаются и при падении
  (`when: always`), процент покрытия берётся регулярным выражением из `--coverage-text`. `APP_KEY` в YAML —
  тестовый, не секрет. О самих тестах — в [тестировании PHP](../../../../testing/php-testing/index.md).
- **Сборка.** Только на default-ветке, после всех проверок. BuildKit rootless не требует privileged, кэш
  слоёв — в registry. Digest образа уходит в `dotenv`-отчёт со сроком жизни 30 дней — это окно, в течение которого
  работает кнопка Rollback.
- **Деплой.** Один образ по digest на оба окружения, отличаются только values. Stage — автоматически, production —
  вручную с подтверждением и только после успешного stage. `resource_group` исключает параллельные выкаты,
  `interruptible: false` и `retry: 0` — прерывание и слепой повтор деплоя.
- **Статус пайплайна.** `when: manual` в `rules` без `allow_failure: true` делает пайплайн `blocked`, пока prod не
  выкачен. Это осознанно: пайплайн default-ветки «не завершён», пока коммит не в production. Если нужен зелёный
  статус сразу после stage — добавь `allow_failure: true`.

Чего в примере нет намеренно: миграции БД (их запускает Helm-хук или отдельный джоб перед `helm upgrade`, правила —
в [zero-downtime migrations](../../../../databases/migrations/zero-downtime/index.md)), smoke-тесты после stage,
review apps, сканеры безопасности. Настройки анализаторов — в
[статическом анализе](../../../../languages/php/static-analysis/index.md).

### Уязвимости: пороги, исключения, образы

Джоб `audit` из примера блокирует сборку при любой находке. На живом проекте это быстро приводит к
`allow_failure: true` и к тому, что джоб никто не читает. Рабочая схема — явный порог и исключения с владельцем.

**Порог.** Блокируют то, что реально чинят в этот же день, остальное — отчётом:

| Уровень | MR-пайплайн | Пайплайн default-ветки | Scheduled |
|---|---|---|---|
| critical, high с доступным исправлением | блокирует | блокирует | блокирует, уведомление |
| medium, low | не блокирует | не блокирует | отчёт, задача в бэклог |
| без исправления (unfixed) | не блокирует | не блокирует | отчёт; пересмотр при выходе патча |
| abandoned-пакет | не блокирует | не блокирует | отчёт |

Для Composer порог и исключения живут в `composer.json` (блок `config.policy`, см.
[Composer](../../../../languages/php/composer/index.md)); `composer audit` возвращает 0, если нарушений нет, и 1,
если есть:

```json
{
    "config": {
        "policy": {
            "advisories": {
                "ignore-severity": ["low", "medium"],
                "ignore-id": {
                    "GHSA-xxxx-xxxx-xxxx": {
                        "on-block": false,
                        "reason": "SHOP-1234 до 2027-01-31: уязвимый компонент не используется, обновление требует PHP 8.5"
                    }
                }
            },
            "abandoned": {
                "audit": "report"
            }
        }
    }
}
```

**Исключения.** Каждое — с причиной, задачей и датой пересмотра; без даты исключение становится вечным.

- У Composer поля срока нет: дату пишут в `reason`, а пересмотр обеспечивает ревью `composer.json` и
  scheduled-джоб. `on-block: false` снимает запрет на установку версии, но оставляет находку в отчёте `audit`;
  `on-audit: false` — наоборот.
- Trivy поддерживает срок прямо в `.trivyignore`: после даты исключение перестаёт действовать, и джоб снова падает.

```text
CVE-2026-12345 exp:2027-01-31
```

- Исключение — это коммит: он проходит ревью, а в `git blame` видно, кто и когда принял риск. Глобальные
  `--ignore-severity high` в команде джоба или `allow_failure: true` такого следа не оставляют.

**Образы.** `composer audit` видит только PHP-зависимости. Пакеты ОС базового образа, расширения и бинарники
проверяет сканер образов — после сборки, по digest, до деплоя:

```yaml
image_scan:
  stage: build
  image:
    name: aquasec/trivy:0.67.2
    entrypoint: [""]
  needs:
    - job: build_image
      artifacts: true
  variables:
    TRIVY_USERNAME: $CI_REGISTRY_USER
    TRIVY_PASSWORD: $CI_REGISTRY_PASSWORD
  script:
    - >
      trivy image
      --severity HIGH,CRITICAL
      --ignore-unfixed
      --exit-code 1
      --ignorefile .trivyignore
      "$CI_REGISTRY_IMAGE@$IMAGE_DIGEST"
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

- `--ignore-unfixed` убирает уязвимости, для которых дистрибутив ещё не выпустил исправление: блокировать по ним
  бессмысленно, действие невозможно. `--severity` задаёт порог, `--exit-code 1` делает джоб красным.
- Джобы деплоя получают `needs` на `image_scan`: непроверенный образ в окружение не уходит.
- Образ стареет без коммитов: тот же джоб в scheduled-пайплайне сканирует образ, который сейчас в production.
- Встроенный вариант GitLab — шаблон `Jobs/Container-Scanning.gitlab-ci.yml` (тоже Trivy): переменные `CS_IMAGE`,
  `CS_SEVERITY_THRESHOLD`, `CS_IGNORE_UNFIXED`, отчёт `gl-container-scanning-report.json`. На Free и Premium это
  джоб с отчётом-артефактом; находки в MR и на вкладке Security, а также allowlist (`vulnerability-allowlist.yml`)
  — Ultimate.
- Меньше пакетов в образе — меньше находок и шума: минимальный базовый образ и multi-stage сборка без
  dev-инструментов в финальной стадии.

## Composer-пакет

У пакета нет `composer.lock` в репозитории и нет деплоя; его задача — доказать совместимость с диапазоном версий PHP
и зависимостей и опубликовать версию по тегу.

```yaml
stages:
  - check
  - test
  - publish

workflow:
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
    - if: $CI_COMMIT_TAG

default:
  image: registry.example.com/platform/php-ci:8.4
  interruptible: true

variables:
  COMPOSER_CACHE_DIR: $CI_PROJECT_DIR/.composer-cache

.composer:
  cache:
    key: composer-downloads
    paths:
      - .composer-cache/
  before_script:
    - composer update --no-interaction --prefer-dist --no-progress $COMPOSER_FLAGS

quality:
  stage: check
  extends: .composer
  script:
    - composer validate --strict
    - vendor/bin/php-cs-fixer check --diff --show-progress=none
    - vendor/bin/phpstan analyse --no-progress
    - composer audit

tests:
  stage: test
  extends: .composer
  needs: []
  image: registry.example.com/platform/php-ci:$PHP_VERSION
  parallel:
    matrix:
      - PHP_VERSION: ["8.3", "8.4", "8.5"]
        COMPOSER_FLAGS: ["--prefer-lowest", "--prefer-stable"]
  script:
    - vendor/bin/phpunit --log-junit junit.xml
  artifacts:
    when: always
    expire_in: 1 week
    reports:
      junit: junit.xml

publish:
  stage: publish
  image: curlimages/curl:8.11.1
  cache: []
  rules:
    - if: $CI_COMMIT_TAG =~ /^v?\d+\.\d+\.\d+$/
  script:
    - >
      curl --fail-with-body
      --header "Job-Token: $CI_JOB_TOKEN"
      --data "tag=$CI_COMMIT_TAG"
      "$CI_API_V4_URL/projects/$CI_PROJECT_ID/packages/composer"
```

- Матрица 3 × 2: каждая версия PHP с минимальными (`--prefer-lowest`) и максимальными (`--prefer-stable` без
  понижения) версиями зависимостей.
  `--prefer-lowest` ловит заниженные ограничения в `composer.json` — самую частую причину «у нас работает, у
  потребителя нет».
- Кэшируется только каталог загрузок Composer: `vendor/` без lock-файла зависит от матрицы и дня запуска.
- `publish` регистрирует тег в package registry GitLab. Потребитель подключает репозиторий типа `composer` с
  адресом `https://<host>/api/v4/group/<group_id>/-/packages/composer/packages.json`, а в CI аутентифицируется job
  token: `composer config --auth gitlab-token.$CI_SERVER_HOST gitlab-ci-token "$CI_JOB_TOKEN"`. Проект-потребитель
  должен быть в job token allowlist проекта пакета (см. [переменные и секреты](../variables-and-secrets/index.md)).
- Тег должен совпадать с версией, которую ждёт Composer; `version` в `composer.json` не указывают. О ограничениях
  версий и приватных репозиториях — в [Composer](../../../../languages/php/composer/index.md).
- Общие джобы `quality` и `tests` для десятка пакетов — кандидат в
  [CI/CD component](../config-reuse/index.md) с inputs для версий PHP.

## Оптимизация времени

Сначала измерить: страница пайплайна показывает длительность джобов и граф `needs`, Analyze → CI/CD analytics —
динамику длительности и долю успешных пайплайнов. Время джоба делится на ожидание раннера, подготовку (образ,
клонирование, кэш, артефакты) и сам скрипт; оптимизировать нужно самую большую часть критического пути.

| Где теряется время | Признак | Что делать |
|---|---|---|
| очередь | джоб долго в `pending` | `concurrent` и `limit`, автомасштабирование, `interruptible` для MR |
| скачивание образа | `Pulling docker image` десятки секунд | компактный CI-образ, `if-not-present`, registry рядом, Dependency Proxy |
| клонирование | `Fetching changes` на большом репозитории | `GIT_DEPTH`, `GIT_STRATEGY: fetch`, `none` для джобов без кода |
| кэш | распаковка дольше установки | ключ по lock-файлу, `FF_USE_FASTZIP`, не кэшировать лишнее |
| артефакты | `Downloading artifacts` в каждом джобе | `needs:artifacts: false`, `dependencies: []` |
| ожидание стадии | быстрый джоб ждёт медленного соседа | `needs` |
| тесты | самый длинный джоб | `parallel`, параллельный раннер тестов, разделение unit и integration |
| сборка образа | каждый раз с нуля | registry cache `mode=max`, порядок слоёв Dockerfile |
| лишние джобы | всё запускается на любое изменение | `rules:changes`, сборка только на default-ветке |
| падения в конце | 15 минут тестов, потом ошибка стиля | дешёвые проверки раньше, `on_job_failure: all` |

- Параллельные тесты: `parallel: 4` плюс разбиение по `CI_NODE_INDEX`, либо `php artisan test --parallel` внутри
  одного джоба (тогда каждому процессу нужна своя БД — Laravel создаёт их сам с суффиксом токена процесса).
- `retry` на упавших тестах прячет flaky-тесты и удваивает время; повтор — только для инфраструктурных причин.
- Собственный CI-образ с расширениями PHP экономит минуты на каждом джобе по сравнению с `docker-php-ext-install`
  в `before_script`.
- Цель по времени — обратная связь в MR за единицы минут: от неё напрямую зависит lead time for changes
  (см. [DORA-метрики](../../../../operational-excellence/dora-metrics/index.md)).

## Отладка

- **Pipeline editor** (Build → Pipeline editor): проверка синтаксиса на лету, вкладка Validate с симуляцией
  пайплайна для выбранной ветки, вкладка Full configuration — итоговый YAML после `include`, `extends` и
  `!reference`. Первый шаг при вопросе «почему джоб не такой, как я написал».
- **CI Lint** (ссылка из редактора и со страницы пайплайнов) и API `POST /projects/:id/ci/lint`: проверка
  произвольного фрагмента в
  контексте проекта; с симуляцией показывает, какие джобы попадут в пайплайн.
- **`glab ci lint`** — то же из терминала через API инстанса; `glab ci status` и `glab ci trace` — статус и лог
  джоба без браузера.
- **`gitlab-ci-local`** — сторонний инструмент, запускающий джобы локально в Docker без GitLab. Хорош для отладки
  `script` и `rules`; не воспроизводит раннер полностью (protected-переменные, `id_tokens`, часть `include`,
  артефакты между пайплайнами).
- **`CI_DEBUG_TRACE: "true"`** в `variables` джоба включает трассировку оболочки: в лог попадают все команды и
  значения всех переменных, включая секреты (замаскированные — как `[MASKED]`). Лог такого джоба видят роли от
  Developer. Включать точечно, на один джоб, после — удалить лог. Не задавать на уровне раннера: там проверки ролей
  нет.
- **`CI_DEBUG_SERVICES: "true"`** выводит в лог джоба логи контейнеров `services` — первое средство, когда
  PostgreSQL или Redis «не поднялся».
- Воспроизвести окружение джоба локально: `docker run --rm -it -v "$PWD:/app" -w /app <образ джоба> sh` и
  выполнить команды `script` вручную.

## Типичные ошибки

| Симптом | Причина | Что делать |
|---|---|---|
| `SQLSTATE[08006] Connection refused` в начале тестов | сервис ещё не готов | цикл `pg_isready`, `CI_DEBUG_SERVICES` |
| `php_network_getaddresses: getaddrinfo failed` для `postgres` | неверный hostname сервиса | `alias` и совпадающий `DB_HOST` |
| `composer install` каждый раз качает всё | ключ кэша не совпал, кэш локальный на другом раннере | ключ по `composer.lock`, распределённый кэш |
| `Your lock file does not contain a compatible set of packages` | PHP в CI-образе не тот, что в `config.platform` | одна версия PHP в образе, lock-файле и продакшене |
| покрытие не показывается в MR | нет драйвера покрытия или regex не совпал с выводом | PCOV или Xdebug в образе, `--coverage-text` |
| `IMAGE_DIGEST` пуст в деплое | нет `needs` с артефактами на джоб сборки, истёк `dotenv` | `needs: build_image`, срок `expire_in` |
| `config contains unknown keys` | опечатка в ключе или съехавший отступ | Pipeline editor |
| `Pipeline creation timed out while evaluating rules` | слишком много джобов и `rules:changes` | сократить джобы, parent-child |
| MR не вливается: `Checking pipeline status` | `workflow:rules` не создаёт пайплайн для MR | правило для `merge_request_event` |
| тесты зелёные локально, красные в CI | другой порядок тестов, общая БД между параллельными джобами | изоляция БД, `--order-by=random` локально |

## Чек-лист

- Пайплайн MR даёт ответ за минуты; критический путь известен и измеряется.
- Все джобы работают без кэша; `pull-push` делает один джоб.
- Отчёты `junit` и покрытия загружаются при падении.
- Образ собирается один раз и только после проверок; деплой по digest.
- Stage — автоматически, production — вручную, оба с `environment`, `resource_group`, `interruptible: false`.
- Версия PHP одинакова в CI-образе, `config.platform` и продакшен-образе.
- Конфигурация проходит CI Lint с симуляцией для MR и default-ветки.

## Источники

- [CI/CD YAML syntax reference](https://docs.gitlab.com/ci/yaml/)
- [Caching in GitLab CI/CD](https://docs.gitlab.com/ci/caching/)
- [Services](https://docs.gitlab.com/ci/services/)
- [Unit test reports](https://docs.gitlab.com/ci/testing/unit_test_reports/) и
  [Code coverage](https://docs.gitlab.com/ci/testing/code_coverage/)
- [Use BuildKit to build Docker images](https://docs.gitlab.com/ci/docker/using_buildkit/)
- [Composer packages in the package registry](https://docs.gitlab.com/user/packages/composer_repository/)
- [Composer: Config — policy](https://getcomposer.org/doc/06-config.md#policy) и
  [Composer: audit](https://getcomposer.org/doc/03-cli.md#audit)
- [Trivy: Filtering](https://trivy.dev/latest/docs/configuration/filtering/)
- [Container scanning](https://docs.gitlab.com/user/application_security/container_scanning/)
- [Pipeline efficiency](https://docs.gitlab.com/ci/pipelines/pipeline_efficiency/)
- [Debugging CI/CD pipelines](https://docs.gitlab.com/ci/debugging/)
- [CI Lint API](https://docs.gitlab.com/api/lint/)
- [gitlab-ci-local](https://github.com/firecow/gitlab-ci-local)
