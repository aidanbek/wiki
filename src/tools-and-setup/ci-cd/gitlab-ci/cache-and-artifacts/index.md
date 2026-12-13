# Кэш и артефакты

Кэш и артефакты решают разные задачи, хотя оба «передают файлы между джобами». Кэш — необязательное ускорение:
зависимости, которые можно скачать заново. Артефакт — результат джоба, без которого следующий джоб не имеет смысла
или который нужен человеку и GitLab после пайплайна. Перепутать их — получить либо нестабильный пайплайн, либо
хранилище, забитое копиями `vendor/`. Сверено с документацией GitLab 19.6.

## Сравнение

| | Кэш | Артефакты |
|---|---|---|
| назначение | ускорить повторную установку зависимостей | передать результат дальше, показать в MR, скачать |
| где лежит | на раннере или в объектном хранилище раннера | в GitLab (диск или object storage инстанса) |
| область видимости | проект, между пайплайнами и ветками (по ключу) | один пайплайн; из других — через API и `needs:project` |
| гарантия наличия | нет: кэш может отсутствовать, джоб обязан работать без него | да: нет артефакта — зависимый джоб падает |
| срок жизни | пока не вытеснен или не очищен | `expire_in`, по умолчанию 30 дней |
| порядок восстановления | сначала кэш | затем артефакты (при совпадении путей перезапишут кэш) |
| пути | только внутри каталога проекта | только внутри каталога проекта |

Правило: зависимости (`vendor/`, кэш Composer, кэш PHPStan) — в кэш; то, что построено из конкретного коммита
(отчёты, собранные ассеты, сгенерированный файл дочернего пайплайна), — в артефакты. Docker-образ не идёт ни туда,
ни туда — он публикуется в registry.

## Ключи кэша

```yaml
variables:
  COMPOSER_CACHE_DIR: $CI_PROJECT_DIR/.composer-cache

.composer_cache:
  cache:
    - key:
        files:
          - composer.lock
        prefix: vendor-php84
      paths:
        - vendor/
      policy: pull
    - key: composer-downloads
      paths:
        - .composer-cache/
      policy: pull

vendor:
  stage: .pre
  cache:
    - key:
        files:
          - composer.lock
        prefix: vendor-php84
      paths:
        - vendor/
      policy: pull-push
      when: on_success
    - key: composer-downloads
      paths:
        - .composer-cache/
      policy: pull-push
  script:
    - composer install --no-interaction --prefer-dist --no-progress

phpstan:
  stage: test
  extends: .composer_cache
  script:
    - composer install --no-interaction --prefer-dist --no-progress
    - vendor/bin/phpstan analyse --no-progress
```

- `cache:key` по умолчанию — строка `default`: все джобы проекта без ключа делят один архив и затирают его друг
  другу.
- `cache:key:files` — ключ из SHA последних коммитов, менявших перечисленные файлы. Для `vendor/` ключ по
  `composer.lock` означает: lock не менялся — кэш точно актуален. `prefix` разводит кэши разных версий PHP или
  разных джобов. Если ни одного файла нет, ключ получается `<prefix>-default`. Лимит — 2 файла (с 19.5 до 10 под
  feature flag, по умолчанию выключен).
- Ключ по ветке (`$CI_COMMIT_REF_SLUG`) даёт холодный кэш в каждой новой ветке; его спасают `fallback_keys`.
- `policy`: `pull-push` (по умолчанию) — скачать в начале, залить в конце; `pull` — только скачать; `push` —
  только залить. Заливка — это архивация и отправка всего каталога в каждом джобе, поэтому один джоб делает
  `pull-push`, остальные — `pull`.
- `when`: `on_success` (по умолчанию), `on_failure`, `always`. `always` полезен для кэша, который накапливается и
  при упавших тестах.
- У джоба до четырёх кэшей (список под `cache`).
- Джоб с `policy: pull` всё равно выполняет `composer install`: при тёплом `vendor/` это секунды, при промахе —
  полноценная установка. Джоб, который падает без кэша, сломан.

### Fallback keys

```yaml
phpstan:
  cache:
    key: phpstan-$CI_COMMIT_REF_SLUG
    fallback_keys:
      - phpstan-$CI_DEFAULT_BRANCH
      - phpstan-default
    paths:
      - var/phpstan/
  script:
    - vendor/bin/phpstan analyse --no-progress
```

Порядок поиска: `cache:key`, затем `fallback_keys` по очереди (до пяти на кэш), затем глобальная переменная
`CACHE_FALLBACK_KEY`. Берётся первый найденный архив. Заливка всегда идёт под основным ключом. Так новая ветка
стартует с кэша default-ветки и дальше ведёт свой.

### Protected- и непротектед-кэши

К ключу автоматически добавляется суффикс `-protected` или `-non_protected`: пайплайны защищённых веток и тегов
(запущенные пользователем с ролью Maintainer и выше — уточнение с 18.4.5) пишут в один кэш, остальные — в другой.
Это защита от отравления кэша: без неё MR из feature-ветки мог бы положить изменённый `vendor/`, который затем
попадёт в сборку релиза.

Следствия:

- fallback на `phpstan-main` из MR-пайплайна читает `phpstan-main-non_protected`, то есть кэш, который кто-то
  должен был залить из непротектед-пайплайна. Кэш default-ветки для MR недоступен, пока включена настройка
  **Use separate caches for protected branches** (Settings → CI/CD → General pipelines);
- выключать её стоит только если всем с ролью Developer доверяют так же, как maintainers; альтернатива для
  отдельного кэша — `cache:unprotect: true`.

## Где физически лежит кэш

| Executor | Место | Виден другим раннерам |
|---|---|---|
| shell | `/home/gitlab-runner/cache/<group>/<project>/<key>/cache.zip` | нет |
| docker | Docker-том на хосте раннера (`/var/lib/docker/volumes/<id>/_data/...`) | нет |
| kubernetes | внутри пода, исчезает вместе с ним | нет — без распределённого кэша кэша по сути нет |
| любой + `[runners.cache]` | объект в S3, GCS или Azure Blob | да, при общем бакете |

```toml
[[runners]]
  name = "docker-01"
  executor = "docker"
  [runners.cache]
    Type = "s3"
    Path = "ci-cache"
    Shared = true
    MaxUploadedArchiveSize = 2147483648
    [runners.cache.s3]
      ServerAddress = "minio.example.com:9000"
      AccessKey = "ci-cache"
      SecretKey = "change-me"
      BucketName = "gitlab-runner-cache"
      BucketLocation = "us-east-1"
```

- `Shared = true` убирает из пути токен раннера — кэш становится общим для всех раннеров с этим бакетом. Без него
  каждый раннер ведёт свой кэш даже в общем бакете.
- Локальный кэш при нескольких раннерах даёт «лотерею»: джоб попал на другой хост — кэша нет. Либо один раннер на
  проект, либо распределённый кэш.
- Раннер не чистит бакет: старые ключи удаляет lifecycle-правило хранилища (например, 14 дней).
  `MaxUploadedArchiveSize` защищает от случайной заливки гигабайтного каталога.
- Скачивание и распаковка большого архива бывают медленнее чистой установки. `FF_USE_FASTZIP: "true"` и
  `CACHE_COMPRESSION_LEVEL: fastest` ускоряют архивацию; `CACHE_REQUEST_TIMEOUT` (по умолчанию 10 минут)
  ограничивает передачу.
- Очистить кэш: Build → Pipelines → Clear runner caches (меняет внутренний индекс в имени ключа, старые архивы не
  удаляются) или сменить `prefix`.

Для Composer кэшируют два разных каталога. `vendor/` по ключу от `composer.lock` — самый быстрый вариант: при
попадании `composer install` ничего не скачивает. Кэш загрузок (`COMPOSER_CACHE_DIR`, перенесённый внутрь проекта,
иначе его нельзя закэшировать) полезен, когда lock меняется часто: установка идёт из локальных zip-архивов.
Подробности самого Composer — на странице [Composer](../../../../languages/php/composer/index.md).

## Артефакты

```yaml
tests:
  stage: test
  script:
    - vendor/bin/phpunit --log-junit reports/junit.xml --coverage-cobertura reports/cobertura.xml --coverage-text
  coverage: '/^\s*Lines:\s*\d+\.\d+\%/'
  artifacts:
    when: always
    expire_in: 1 week
    paths:
      - storage/logs/
    exclude:
      - storage/logs/.gitignore
    reports:
      junit: reports/junit.xml
      coverage_report:
        coverage_format: cobertura
        path: reports/cobertura.xml

phpstan:
  stage: test
  script:
    - vendor/bin/phpstan analyse --no-progress --error-format=gitlab > reports/phpstan.json
  artifacts:
    when: always
    expire_in: 1 week
    reports:
      codequality: reports/phpstan.json
```

- `artifacts:when` — `on_success` (по умолчанию), `on_failure`, `always`. Отчёты тестов нужны именно при падении,
  поэтому `always`.
- `expire_in`: без него действует настройка инстанса, по умолчанию 30 дней; `never` — хранить вечно. Отсчёт идёт с
  момента загрузки. Артефакты последнего успешного пайплайна каждой ветки не удаляются по истечении срока, пока
  включено «Keep artifacts from most recent successful jobs».
- `artifacts:access` — `all` (по умолчанию), `developer`, `maintainer` (с 18.4), `none`. В публичных и internal
  проектах артефакты с дампами и логами стоит закрывать.
- `artifacts:reports` — файлы, которые GitLab разбирает сам. Они загружаются и при падении джоба, но в браузере
  артефактов их не видно, пока тот же файл не указан в `paths`.

| Отчёт | Что даёт | Лицензия |
|---|---|---|
| `junit` | вкладка Tests пайплайна, сводка упавших и новых тестов в MR | Free |
| `coverage_report` (cobertura, jacoco) | подсветка покрытых строк в diff MR | Free |
| `codequality` | виджет качества в MR; формат Code Climate JSON | Free (аннотации в diff — выше) |
| `dotenv` | переменные из файла `KEY=value` для последующих джобов | Free |
| `sast`, `secret_detection` | находки сканеров в MR | Free (dashboard — Ultimate) |
| `terraform` | сводка `plan` в MR | Free |
| `dependency_scanning`, `container_scanning`, `dast` | отчёты безопасности | Ultimate |

Процент покрытия в бейдже и MR берётся не из `coverage_report`, а из ключа `coverage`: регулярное выражение (RE2)
применяется к логу джоба, берётся последнее совпадение. Поэтому PHPUnit запускают с `--coverage-text`.
PHPStan (`--error-format=gitlab`) и PHP-CS-Fixer (`--format=gitlab`) умеют выдавать отчёт в формате `codequality`
сами; о настройке анализаторов — в [статическом анализе](../../../../languages/php/static-analysis/index.md).

### dependencies и needs:artifacts

По умолчанию джоб скачивает артефакты **всех** джобов предыдущих стадий. В пайплайне с тяжёлыми артефактами каждый
джоб тратит время на ненужную загрузку.

```yaml
build_assets:
  stage: build
  script:
    - npm ci
    - npm run build
  artifacts:
    expire_in: 1 day
    paths:
      - public/build/

lint:
  stage: test
  dependencies: []
  script:
    - composer lint

build_image:
  stage: package
  needs:
    - job: build_assets
      artifacts: true
    - job: tests
      artifacts: false
  script:
    - ./ci/build.sh
```

- `dependencies` — список джобов предыдущих стадий, чьи артефакты скачать; `[]` — не скачивать ничего. На порядок
  выполнения не влияет.
- `needs` меняет и порядок, и артефакты: скачиваются только артефакты джобов из `needs`, `artifacts: false`
  отключает и это. Работает и внутри одной стадии.
- Совмещать `dependencies` и `needs` в одном джобе не следует: `dependencies` обязан быть подмножеством `needs`.
- Если артефакт нужного джоба истёк или удалён, зависимый джоб падает. Типичный случай — retry деплоя через
  неделю после сборки при `expire_in: 1 day`.

`dotenv`-отчёт — способ передать значение, а не файл: джоб сборки пишет `IMAGE_DIGEST=sha256:...` в файл, GitLab
превращает его в переменную для джобов, которые зависят от него через `needs` или `dependencies`. В `rules:if` и
`workflow` такие переменные недоступны — они появляются после создания пайплайна.

## Типичные ошибки

| Симптом | Причина | Что делать |
|---|---|---|
| кэш «то есть, то нет» | несколько раннеров с локальным кэшем | распределённый кэш с `Shared = true` |
| в MR кэш всегда холодный | ключ по ветке без fallback; разделение protected и non-protected | `fallback_keys`, ключ по `composer.lock` |
| в `vendor/` не те версии пакетов | ключ не зависит от `composer.lock` | `cache:key:files` |
| джобы затирают кэш друг друга | общий ключ `default`, разные `paths` | отдельные ключи или `prefix` |
| `No URL provided, cache will not be uploaded` | распределённый кэш настроен с ошибкой или нет прав на бакет | проверить `[runners.cache]` и политику бакета |
| `WARNING: vendor/: no matching files` | путь вне каталога проекта или каталог не создан | пути только относительно `$CI_PROJECT_DIR` |
| джоб минуту «Downloading artifacts» | скачиваются артефакты всех предыдущих стадий | `dependencies: []` или `needs` |
| хранилище артефактов растёт | нет `expire_in`, в артефактах `vendor/` | срок жизни, зависимости — в кэш |
| `This job could not start because it could not retrieve the needed artifacts` | артефакт истёк | увеличить `expire_in` или перезапустить джоб-источник |

## Чек-лист

- У каждого кэша осмысленный ключ: lock-файл для зависимостей, ветка с fallback для накопительных кэшей.
- `pull-push` делает один джоб, остальные — `pull`; все джобы работают и без кэша.
- При нескольких раннерах или Kubernetes-executor включён распределённый кэш, у бакета есть lifecycle-правило.
- У всех артефактов задан `expire_in`; отчёты тестов — с `when: always`.
- Джобы не скачивают лишние артефакты.
- В артефактах нет секретов и `.env`.

## Источники

- [Caching in GitLab CI/CD](https://docs.gitlab.com/ci/caching/)
- [Job artifacts](https://docs.gitlab.com/ci/jobs/job_artifacts/)
- [CI/CD artifacts reports types](https://docs.gitlab.com/ci/yaml/artifacts_reports/)
- [CI/CD YAML syntax reference: cache, artifacts, needs, dependencies](https://docs.gitlab.com/ci/yaml/)
- [GitLab Runner advanced configuration: the runners.cache section](https://docs.gitlab.com/runner/configuration/advanced-configuration/)
- [Code coverage](https://docs.gitlab.com/ci/testing/code_coverage/)
- [CI/CD Admin area settings](https://docs.gitlab.com/administration/settings/continuous_integration/)
