# Переиспользование конфигурации: include, extends, components

Один `.gitlab-ci.yml` на 600 строк, скопированный в двадцать репозиториев, — главный источник расхождений между
сервисами. GitLab даёт четыре уровня переиспользования: внутри файла (`default`, `extends`, `!reference`, якоря),
между файлами (`include`), между проектами с версиями и типизированными параметрами (CI/CD components и
`spec:inputs`) и между пайплайнами (`trigger`). Сверено с документацией GitLab 19.6.

## Что выбрать

| Задача | Инструмент |
|---|---|
| общие `image`, `before_script`, `retry` для всех джобов файла | `default` |
| общий «скелет» джоба с переопределением отдельных ключей | `extends` и скрытые джобы (`.name`) |
| вставить кусок `script` или `rules` из другого джоба | `!reference` |
| повторить фрагмент внутри одного файла | YAML-якорь (через `include` не работает) |
| разнести конфигурацию по файлам репозитория | `include:local` |
| общий шаблон команды для многих репозиториев | `include:project` с `ref`, лучше — component |
| версионируемый блок с проверяемыми параметрами | CI/CD component + `spec:inputs` |
| разные наборы джобов для частей монорепозитория | parent-child пайплайны |
| запустить пайплайн другого проекта | multi-project пайплайн |

## default, extends, !reference

```yaml
default:
  image: registry.example.com/platform/php-ci:8.4
  interruptible: true
  tags:
    - docker
  before_script:
    - composer install --no-interaction --prefer-dist --no-progress

.rules_mr_and_main:
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH

.php_job:
  stage: check
  variables:
    APP_ENV: testing
  cache:
    key:
      files:
        - composer.lock
    paths:
      - vendor/
    policy: pull
  script:
    - php -v

phpstan:
  extends: .php_job
  rules:
    - !reference [.rules_mr_and_main, rules]
    - if: $CI_PIPELINE_SOURCE == "schedule"
  variables:
    PHPSTAN_MEMORY: 1G
  script:
    - !reference [.php_job, script]
    - vendor/bin/phpstan analyse --no-progress --memory-limit=$PHPSTAN_MEMORY

docs_links:
  image: alpine:3.22
  inherit:
    default: [interruptible, tags]
  script:
    - ./ci/check-links.sh
```

**default.** Значения по умолчанию для джобов: `image`, `services`, `before_script`, `after_script`, `cache`,
`artifacts`, `retry`, `timeout`, `tags`, `interruptible`, `hooks`, `id_tokens`. Джоб, задавший ключ сам, заменяет
значение целиком, слияния нет. Глобальные `image`, `services`, `cache`, `before_script`, `after_script` вне `default`
— deprecated. `inherit:default` и `inherit:variables` ограничивают наследование: `false` или список ключей.

**extends.** Сливает джоб с родителем, до 11 уровней вложенности, принимает список родителей (поздний побеждает).
Правила слияния — источник большинства сюрпризов:

- хэши сливаются по ключам: `variables` потомка дополняют родительские, а `cache` — тоже хэш, поэтому
  `policy: pull` родителя останется, если потомок переопределил только `key`;
- массивы заменяются целиком: `script`, `rules`, `tags`, `services`, `needs` потомка полностью вытесняют
  родительские. «Добавить одну команду к скрипту родителя» через `extends` нельзя — для этого `!reference`.

**!reference.** Подставляет значение ключа другого джоба: `!reference [.job, script]`, путь может быть глубже
(`[.job, cache, paths]`). Работает через `include`, вложенность — до 10 уровней. Внутри `script` массив
разворачивается в общий список команд, внутри `rules` — в общий список правил.

**Якоря.** `&name`, `*name`, `<<: *name` — механизм YAML, раскрывается парсером до GitLab. Действуют только в
пределах одного файла: якорь из включённого файла недоступен. В новых конфигурациях `extends` и `!reference`
закрывают те же задачи и видны на вкладке Full configuration редактора.

## include

```yaml
include:
  - local: ci/php.yml
  - local: ci/deploy/*.yml
    rules:
      - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  - project: platform/ci-templates
    ref: v3.2.0
    file:
      - /php/quality.yml
      - /docker/build.yml
  - template: Jobs/Secret-Detection.gitlab-ci.yml
  - remote: https://ci.example.com/templates/sonar.yml
    integrity: sha256-L3/GAoKaw0Arw6hDCKeKQlV1QPEgHYxGBHsH4zG1IY8=
  - component: $CI_SERVER_FQDN/platform/ci-components/helm-deploy@2.1.0
    inputs:
      environment: staging
```

| Тип | Откуда | Особенности |
|---|---|---|
| `local` | тот же репозиторий, тот же коммит | поддерживает `*` и `**` |
| `project` | другой проект инстанса | `ref` — тег, ветка или SHA; запускающему нужен доступ на чтение |
| `template` | шаблоны, поставляемые с GitLab | версия шаблона меняется вместе с инстансом |
| `remote` | публичный URL | `integrity` (с 17.9) фиксирует SHA-256 содержимого |
| `component` | CI/CD component | версия после `@`, параметры в `inputs` |

- Файлы сливаются в порядке перечисления, основной `.gitlab-ci.yml` — последним и побеждает. Слияние такое же,
  как у `extends`: хэши по ключам, массивы целиком. Чтобы изменить включённый джоб, достаточно объявить джоб с
  тем же именем и нужными ключами.
- Лимит — 150 включений на пайплайн с учётом вложенных; все должны разрешиться за 30 секунд.
- `include:project` без `ref` берёт HEAD default-ветки шаблонов: любое изменение там мгновенно меняет пайплайны
  всех потребителей. Фиксируй тег или SHA; ветку шаблонов защищай.
- В `include:rules` доступны `if`, `exists`, `changes`, но не все переменные: пайплайн ещё не создан, переменных
  джобов и `dotenv` нет.
- Правила для MR-пайплайнов, пришедшие только из `include`, не делают проект «настроенным на MR-пайплайны» с точки
  зрения GitLab — определи их в основном файле.

## spec:inputs

Заголовок `spec` отделяется от тела `---` и описывает параметры файла. В отличие от переменных, inputs проверяются
при создании пайплайна, подставляются текстом до разбора YAML и не утекают в окружение джобов.

```yaml
spec:
  inputs:
    stage:
      default: deploy
    environment:
      description: Имя окружения GitLab
      options: [staging, production]
    replicas:
      type: number
      default: 2
    wait:
      type: boolean
      default: true
    release_name:
      regex: ^[a-z][a-z0-9-]{1,40}$
---
deploy_$[[ inputs.environment ]]:
  stage: $[[ inputs.stage ]]
  environment:
    name: $[[ inputs.environment ]]
  script:
    - helm upgrade --install $[[ inputs.release_name ]] ./chart --set replicaCount=$[[ inputs.replicas ]]
```

- Типы: `string` (по умолчанию), `number`, `boolean`, `array`. Input без `default` обязателен.
- `options` — до 50 допустимых значений, `regex` (RE2) — только для строк, до 500 inputs на файл.
- Подстановка `$[[ inputs.name ]]` работает в ключах и значениях, поэтому один файл можно включить дважды с
  разными inputs и получить два джоба.
- Inputs принимают `include` любого типа, `trigger:include:inputs` и `trigger:inputs` (с 17.11), а также запуск
  пайплайна вручную, по расписанию и через API.
- Недавнее: `spec:inputs:rules` (18.7), `spec:include` — вынос описания inputs в отдельный файл (GA в 18.9),
  `spec:description` (18.10).

## CI/CD components и catalog

Component — это файл с `spec:inputs`, лежащий в проекте по соглашению и публикуемый релизами. GA с GitLab 17.0.

```text
ci-components/
├── templates/
│   ├── phpstan.yml
│   └── helm-deploy/
│       └── template.yml
├── README.md
└── .gitlab-ci.yml
```

- Адрес: `<fqdn>/<путь проекта>/<имя>@<версия>`. Версия — SHA, тег, ветка, `~latest` или частичный semver (`2`,
  `2.1`). Приоритет при совпадении имён: SHA, затем тег, затем ветка.
- `~latest` и частичные версии работают только для компонентов, опубликованных в catalog; `~latest` не берёт
  пре-релизы. Для продакшен-пайплайнов фиксируй полную версию или SHA: `@2` обновится сам при выходе 2.2.0.
- До 100 компонентов в проекте (до 18.5 — 30).
- `spec:component` (GA в 18.7) открывает контекст `$[[ component.version ]]`, `component.sha`,
  `component.reference`, `component.name` — например, чтобы компонент использовал образ своей же версии.
- Чтобы проект попал в **CI/CD Catalog**, включают переключатель «CI/CD Catalog project» в настройках и создают
  релиз из джоба с ключом `release` (не через Releases API), тег — semver.

```yaml
create_release:
  stage: .post
  image: registry.gitlab.com/gitlab-org/cli:latest
  rules:
    - if: $CI_COMMIT_TAG =~ /^\d+\.\d+\.\d+$/
  script:
    - echo "Release $CI_COMMIT_TAG"
  release:
    tag_name: $CI_COMMIT_TAG
    description: "Release $CI_COMMIT_TAG"
```

Ключ `release` выполняется утилитой `glab`, она должна быть в образе джоба; `release-cli` заменён ею.
На self-managed каталог изначально пуст: свои компоненты публикуют сами, а компоненты GitLab.com (например,
`components/opentofu`) зеркалируют в инстанс.

Компонент против `include:project`: у компонента есть версия, описание параметров с проверкой и страница в каталоге;
`include:project` проще и подходит, пока шаблон один и потребителей немного. Тестировать компонент можно в его же
репозитории: `include: component: $CI_SERVER_FQDN/$CI_PROJECT_PATH/phpstan@$CI_COMMIT_SHA`.

## Downstream-пайплайны

Джоб с ключом `trigger` не исполняется раннером — он создаёт другой пайплайн.

| | Parent-child | Multi-project |
|---|---|---|
| где выполняется | тот же проект, ref и SHA | другой проект, свой ref |
| `CI_PIPELINE_SOURCE` | `parent_pipeline` | `pipeline` |
| виден в списке пайплайнов | нет, только из родителя | да, в целевом проекте |
| вложенность | два уровня дочерних | без ограничений |
| права | те же | запускающему нужно право запускать пайплайны в целевом проекте |

```yaml
api:
  stage: test
  trigger:
    include:
      - local: services/api/.gitlab-ci.yml
        inputs:
          php_version: "8.4"
    strategy: mirror
    forward:
      pipeline_variables: true
  rules:
    - changes:
        - services/api/**/*

generate_config:
  stage: build
  script:
    - php ci/generate-pipeline.php > generated.yml
  artifacts:
    paths:
      - generated.yml

dynamic:
  stage: test
  needs:
    - generate_config
  trigger:
    include:
      - artifact: generated.yml
        job: generate_config
    strategy: mirror

deploy_infra:
  stage: deploy
  variables:
    IMAGE_TAG: $CI_COMMIT_SHA
  trigger:
    project: platform/deployments
    branch: main
    strategy: mirror
```

- **strategy.** Без неё trigger-джоб успешен, как только downstream создан, и родитель зелёный при красном
  потомке. `mirror` (с 18.2) копирует статус downstream-пайплайна и рекомендован; `depend` — прежний вариант, не
  всегда совпадает по статусу (ручные джобы, `allow_failure`) и не рекомендуется. С любой стратегией следующие
  стадии ждут завершения потомка.
- **Переменные.** `variables` trigger-джоба и глобальные YAML-переменные уходят вниз (`forward:yaml_variables`,
  по умолчанию `true`); переменные ручного запуска и расписания — только с `forward:pipeline_variables: true`.
  Переданные сверху переменные перекрывают одноимённые в downstream. Masked-переменные в другой проект так не
  передавай: маскирование не переносится. Предпочтительный способ параметризации — `inputs`.
- **Артефакты.** Дочерний пайплайн забирает артефакт родителя через `needs:pipeline:job`, другой проект — через
  `needs:project` (Premium) или API с `CI_JOB_TOKEN` и allowlist.
- **MR-контекст.** В дочернем пайплайне `CI_PIPELINE_SOURCE` равен `parent_pipeline`, поэтому правила вида
  `merge_request_event` там не срабатывают — проверяй `$CI_MERGE_REQUEST_ID`.
- **Динамические дочерние пайплайны** — способ обойти статичность YAML: набор джобов вычисляется скриптом
  (изменённые пакеты монорепозитория, список тенантов). В сгенерированном файле нельзя использовать переменные в
  `include`.
- **Лимиты.** До 1000 downstream-пайплайнов в иерархии. Отчёты (junit, coverage) дочернего пайплайна в виджетах MR
  показываются с 18.6 и только при `strategy`.

Multi-project пайплайн — основной способ отделить деплой от кода: репозиторий сервиса собирает образ и вызывает
проект деплоя, у которого свои maintainers, protected-переменные и protected environments
(см. [окружения и деплой](../environments-and-deploy/index.md)).

## Типичные ошибки

- Потомок через `extends` потерял родительский `script` или `rules` — массивы не сливаются.
- Якорь, объявленный во включённом файле, «не найден» — якоря не пересекают границы файлов.
- `include:project` без `ref` — чужой коммит сломал все пайплайны разом.
- `Project not found or access denied` при `include` — у запустившего пайплайн пользователя нет доступа к проекту
  шаблонов (типично для ботов и внешних участников).
- Trigger-джоб зелёный, дочерний пайплайн красный — нет `strategy`.
- Общий шаблон определяет `stages` — он перезапишет список стадий потребителя. Шаблон должен принимать стадию через
  input.

## Источники

- [Use CI/CD configuration from other files (include)](https://docs.gitlab.com/ci/yaml/includes/)
- [Optimize GitLab CI/CD configuration files (extends, anchors, !reference)](https://docs.gitlab.com/ci/yaml/yaml_optimization/)
- [CI/CD inputs](https://docs.gitlab.com/ci/inputs/)
- [CI/CD components](https://docs.gitlab.com/ci/components/)
- [Downstream pipelines](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/)
- [CI/CD YAML syntax reference](https://docs.gitlab.com/ci/yaml/)
- [Deprecated keywords](https://docs.gitlab.com/ci/yaml/deprecated_keywords/)
