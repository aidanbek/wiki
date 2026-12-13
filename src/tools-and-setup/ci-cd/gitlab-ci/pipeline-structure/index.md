# Структура пайплайна: stages, needs, rules, workflow

Пайплайн GitLab — это набор джобов, который GitLab собирает из `.gitlab-ci.yml` в момент события (push, открытие MR,
тег, расписание, вызов API). Что попадёт в пайплайн, решают `workflow:rules` (создавать ли пайплайн вообще) и `rules`
каждого джоба; в каком порядке джобы пойдут — `stages` и `needs`. Сверено с документацией GitLab 19.6.

## Типы пайплайнов

| Тип | Когда создаётся | `CI_PIPELINE_SOURCE` | Лицензия |
|---|---|---|---|
| branch | push в ветку | `push` | Free |
| tag | push тега | `push` (заполнен `CI_COMMIT_TAG`) | Free |
| merge request | создан или обновлён MR | `merge_request_event` | Free |
| merged results | то же, но проверяется временный merge-коммит source + target | `merge_request_event` | Premium |
| merge train | MR поставлен в очередь на слияние | `merge_request_event` | Premium |
| scheduled | расписание (cron) | `schedule` | Free |
| manual, API, trigger | кнопка Run pipeline, API, trigger-токен | `web`, `api`, `trigger` | Free |
| дочерний и multi-project | джоб с `trigger` | `parent_pipeline`, `pipeline` | Free |

- **Branch-пайплайн** знает только ветку: `CI_COMMIT_BRANCH` заполнен, переменных `CI_MERGE_REQUEST_*` нет.
- **MR-пайплайн** запускается на коммите source-ветки, `CI_COMMIT_BRANCH` в нём пуст, зато есть
  `CI_MERGE_REQUEST_TARGET_BRANCH_NAME`, `CI_MERGE_REQUEST_DIFF_BASE_SHA`, `CI_MERGE_REQUEST_LABELS`. Создаётся только
  если хотя бы один джоб или `workflow:rules` явно пропускает `merge_request_event`.
- **Merged results** проверяет не ветку, а результат её слияния с текущим target. Если есть конфликт, GitLab
  молча откатывается к обычному MR-пайплайну. Результат устаревает, как только target ушёл вперёд.
- **Merge train** закрывает эту дыру: MR встают в очередь, каждый проверяется поверх всех предыдущих, вливается
  только после зелёного пайплайна. По умолчанию до 20 параллельных пайплайнов на train; упавший MR выбрасывается из
  очереди, пайплайны следующих перезапускаются. Требует включённых merged results. С 19.3 train можно сделать
  обязательным (кнопки «влить в обход» скрываются, API отклоняет прямой merge).
- **Tag- и scheduled-пайплайны**: `rules:changes` в них всегда истинно — сравнивать не с чем.

## Stages и needs

```yaml
stages:
  - check
  - test
  - build
  - deploy

lint:
  stage: check
  script:
    - composer lint

unit:
  stage: test
  needs: []
  script:
    - composer test

build_image:
  stage: build
  needs:
    - job: unit
    - job: lint
      artifacts: false
  script:
    - ./ci/build.sh

deploy_stage:
  stage: deploy
  needs:
    - build_image
    - job: e2e_smoke
      optional: true
  script:
    - ./ci/deploy.sh staging
```

- Без `needs` действует порядок стадий: джобы одной стадии идут параллельно, следующая стадия ждёт завершения
  всей предыдущей. Если `stages` не объявлен — `.pre`, `build`, `test`, `deploy`, `.post`; джоб без `stage` попадает
  в `test`.
- `needs` превращает пайплайн в DAG: джоб стартует, как только завершились перечисленные джобы, не дожидаясь
  остальной стадии. `needs: []` — стартовать сразу.
- Лимит — 50 джобов в `needs` одного джоба (на self-managed администратор может изменить).
- С `needs` джоб скачивает артефакты только перечисленных джобов; `artifacts: false` отключает скачивание
  (подробнее — в [кэше и артефактах](../cache-and-artifacts/index.md)).
- `optional: true` нужен, когда джоб из `needs` может отсутствовать в пайплайне из-за своих `rules`. Без него
  пайплайн не создаётся с ошибкой `job needs X, but X is not in any previous stage` или `X does not exist`.
- Стадии `.pre` и `.post` всегда первая и последняя; пайплайн, состоящий только из них, не запускается.

`needs` ускоряет пайплайн только если есть свободные раннеры: DAG убирает ожидание стадии, но не добавляет
параллелизма сверх `concurrent`.

## rules

`rules` — упорядоченный список; первое совпавшее правило определяет судьбу джоба. Ничего не совпало — джоба в
пайплайне нет. Внутри правила условия `if`, `changes`, `exists` объединяются по И.

```yaml
migrations_check:
  script:
    - php artisan migrate --pretend
  rules:
    - if: $CI_PIPELINE_SOURCE == "schedule"
      when: never
    - if: $CI_MERGE_REQUEST_LABELS =~ /skip-db/
      when: never
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
      changes:
        paths:
          - database/migrations/**/*
        compare_to: refs/heads/main
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
      exists:
        - database/migrations/*.php
      when: manual
      allow_failure: true
```

| Ключ | Что проверяет | Что важно |
|---|---|---|
| `if` | выражение над переменными: `==`, `!=`, `=~`, `!~`, `&&`, `\|\|`, скобки | переменные из `script` и `dotenv` здесь не видны |
| `changes` | изменились ли файлы по glob | до 50 шаблонов; в новой ветке без `compare_to` — всегда истина |
| `exists` | есть ли файлы в репозитории | до 50 шаблонов; умеет `project` и `ref` для чужого репозитория |
| `when` | `on_success` (по умолчанию), `manual`, `delayed`, `always`, `on_failure`, `never` | `manual` в `rules` блокирует пайплайн, пока не задан `allow_failure: true` |
| `variables`, `needs`, `interruptible`, `allow_failure` | переопределяют значения джоба при совпадении правила | `rules:needs` заменяет `needs` целиком |

Ловушки `rules:changes`:

- В branch-пайплайне сравнение идёт с предыдущим коммитом push'а, в MR-пайплайне — с базой MR. Для новой ветки
  без `compare_to` правило истинно всегда: «тесты запускаются на всё» в первом пайплайне ветки — это оно.
- В tag-, scheduled- и ручных пайплайнах `changes` истинно. Комбинируй с `if` по `CI_PIPELINE_SOURCE`.
- В merged results `compare_to` даёт неожиданные срабатывания: во временный merge-коммит попадают изменения target.
- Пропущенный по `changes` обязательный джоб при включённом «Pipelines must succeed» блокирует merge, если в
  пайплайне не осталось ни одного джоба.

`only`/`except` — deprecated: работают для обратной совместимости, новых возможностей не получают, даты удаления
нет. Смешивать `only`/`except` и `rules` в одном джобе нельзя — ошибка конфигурации. Переносится так: `only: [main]`
→ `if: $CI_COMMIT_BRANCH == "main"`, `only: [merge_requests]` → `if: $CI_PIPELINE_SOURCE == "merge_request_event"`,
`only: [tags]` → `if: $CI_COMMIT_TAG`, `only:changes` → `rules:changes`.

## workflow:rules и дубли пайплайнов

`workflow:rules` отвечает на вопрос «создавать ли пайплайн» до разбора джобов. Поддерживает `if`, `changes`, `exists`,
`when` (только `always` и `never`), `variables` и `auto_cancel`.

Дубль возникает, когда у ветки есть открытый MR, а джобы разрешены и в branch-, и в MR-пайплайне: один push создаёт
оба. Стандартное решение — пока MR открыт, branch-пайплайн не создавать:

```yaml
workflow:
  name: $PIPELINE_NAME
  auto_cancel:
    on_new_commit: interruptible
    on_job_failure: none
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
      variables:
        PIPELINE_NAME: "MR !$CI_MERGE_REQUEST_IID: $CI_MERGE_REQUEST_TITLE"
    - if: $CI_COMMIT_BRANCH && $CI_OPEN_MERGE_REQUESTS && $CI_PIPELINE_SOURCE == "push"
      when: never
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
      variables:
        PIPELINE_NAME: "main: $CI_COMMIT_TITLE"
      auto_cancel:
        on_new_commit: none
    - if: $CI_COMMIT_TAG
      variables:
        PIPELINE_NAME: "release $CI_COMMIT_TAG"
    - if: $CI_PIPELINE_SOURCE == "schedule"
      variables:
        PIPELINE_NAME: "nightly"
```

- Условие `$CI_PIPELINE_SOURCE == "push"` во втором правиле не даёт заблокировать пайплайны из `trigger` и API.
- Порядок важен: правило с `when: never` стоит до общего правила для веток.
- Если `workflow:rules` запретил все пайплайны для MR, а «Pipelines must succeed» включён, MR зависает на
  `Checking pipeline status`.
- С 19.2 есть настройка проекта «Skip branch pipelines for merge requests» (beta), делающая то же без YAML.

Более жёсткий вариант для trunk-based: пайплайны только для MR, default-ветки и тегов — второе правило не нужно,
feature-ветка без MR не собирается вообще.

## interruptible и auto-cancel

Отмена устаревших пайплайнов управляется тремя вещами: настройкой проекта **Auto-cancel redundant pipelines**,
ключом `interruptible` у джобов и `workflow:auto_cancel`.

| `on_new_commit` | Поведение при новом коммите в ту же ветку |
|---|---|
| `conservative` (по умолчанию) | пайплайн отменяется целиком, пока не стартовал ни один джоб с `interruptible: false` |
| `interruptible` | отменяются только джобы с `interruptible: true`, остальные доработают |
| `none` | ничего не отменяется |

- `interruptible` по умолчанию `false`. Ещё не стартовавший джоб в режиме `conservative` считается прерываемым.
- Практика: `default: interruptible: true`, а у деплоя и миграций — явный `interruptible: false`. Прерванный
  посередине `helm upgrade` или `migrate` хуже потерянных минут раннера.
- `on_job_failure: all` отменяет остальные джобы при первом падении — fail fast для длинных пайплайнов; по
  умолчанию `none`.
- Дочерние пайплайны отменяются вместе с родителем, если их джобы прерываемы; multi-project — нет.
- Для default-ветки отмену обычно выключают (`on_new_commit: none`), иначе при частых merge ни один пайплайн не
  доходит до деплоя и ломается привязка «коммит → деплой».

## Настройки исполнения джоба

```yaml
tests:
  image: registry.example.com/platform/php-ci:8.4
  services:
    - name: postgres:18-alpine
      alias: db
      command: ["postgres", "-c", "fsync=off", "-c", "full_page_writes=off"]
      variables:
        POSTGRES_DB: app_test
        POSTGRES_USER: app
        POSTGRES_PASSWORD: secret
    - name: redis:8-alpine
      alias: cache
  variables:
    DB_HOST: db
    REDIS_HOST: cache
  parallel:
    matrix:
      - SUITE: [Unit, Feature, Integration]
  timeout: 20 minutes
  retry:
    max: 2
    when:
      - runner_system_failure
      - api_failure
      - scheduler_failure
    exit_codes: 137
  script:
    - vendor/bin/phpunit --testsuite "$SUITE"
```

**services.** Дополнительные контейнеры рядом с джобом (Docker- и Kubernetes-executor). Доступны по hostname из
имени образа (`postgres`, для `registry/ns/img` — `registry__ns__img` и `registry-ns-img`) или по `alias`.

- Раннер ждёт, пока у сервиса откроется порт, но не готовности приложения: первые запросы к PostgreSQL могут упасть.
  Лечится циклом `pg_isready` в `before_script` или `HEALTHCHECK_TCP_PORT` в переменных сервиса.
- `services:variables` видны только сервису; переменные джоба видны и сервисам, и джобу.
- Данные сервиса живут один джоб. Для тестов это плюс: `fsync=off` ускоряет PostgreSQL без риска.
- На Kubernetes-executor сервисы — контейнеры того же пода, они доступны и по `localhost`; два сервиса на одном
  порту конфликтуют.

**parallel.** `parallel: N` (до 200) клонирует джоб, в каждом клоне есть `CI_NODE_INDEX` и `CI_NODE_TOTAL` — на них
делят тесты. `parallel:matrix` запускает джоб на каждую комбинацию переменных, не больше 200 комбинаций.
Сослаться на конкретный клон можно через `needs:parallel:matrix`.

**retry.** `max` — 0, 1 или 2 (по умолчанию 0). Без `when` повторяется любое падение, включая упавшие тесты, что
маскирует flaky-тесты. Повторять стоит инфраструктурные сбои: `runner_system_failure`, `api_failure`,
`scheduler_failure`, `stuck_or_timeout_failure` (deprecated с 19.1), `unknown_failure`. `retry:exit_codes` повторяет
по коду выхода скрипта (137 — OOM kill).

**timeout.** Таймаут проекта по умолчанию — 60 минут (минимум 10 минут). `timeout` джоба может быть больше
проектного, но не больше максимального таймаута раннера. Короткий таймаут на тестах — дешёвая защита от зависшего
процесса, который час держит слот раннера. Ожидающий раннера джоб снимается через 24 часа.

**Отложенный и ручной запуск.** `when: delayed` + `start_in: 30 minutes` (от секунды до недели); `when: manual` +
`manual_confirmation: "Выкатить в production?"` (с 17.1) показывает подтверждение перед запуском.

## Типичные ошибки

| Симптом | Причина | Что делать |
|---|---|---|
| два пайплайна на один push | джобы разрешены и для ветки, и для MR | `workflow:rules` с `CI_OPEN_MERGE_REQUESTS` |
| пайплайн не создаётся, ошибок нет | ни одно `workflow:rules` или `rules` не совпало | CI Lint с симуляцией для нужной ветки |
| `job needs X, but X does not exist` | у `X` не сработали `rules` | `optional: true` или одинаковые `rules` |
| `rules:changes` срабатывает всегда | новая ветка, тег или расписание | `compare_to`, условие по `CI_PIPELINE_SOURCE` |
| пайплайн `blocked` вместо `passed` | `when: manual` в `rules` без `allow_failure: true` | задать `allow_failure` осознанно |
| MR-пайплайн не видит protected-переменные | ветка не защищена | см. [переменные и секреты](../variables-and-secrets/index.md) |
| деплой отменён новым коммитом | `interruptible: true` унаследован из `default` | `interruptible: false` у деплоя |

## Чек-лист

- `workflow:rules` перечисляет все нужные источники: MR, default-ветка, теги, расписание.
- Дубли branch- и MR-пайплайнов исключены.
- `only`/`except` заменены на `rules`.
- Быстрые проверки не ждут медленных: `needs` расставлены, критический путь виден на графе.
- Прерываемость задана явно: `interruptible: true` по умолчанию, `false` — у деплоя и миграций.
- `retry` ограничен инфраструктурными причинами, у тестов есть `timeout`.

## См. также

- [Переиспользование конфигурации](../config-reuse/index.md) — `include`, `extends`, дочерние пайплайны.
- [Пайплайн Laravel-сервиса](../laravel-pipeline/index.md) — всё перечисленное в одном файле.

## Источники

- [CI/CD YAML syntax reference](https://docs.gitlab.com/ci/yaml/)
- [Types of pipelines](https://docs.gitlab.com/ci/pipelines/pipeline_types/)
- [Merge request pipelines](https://docs.gitlab.com/ci/pipelines/merge_request_pipelines/)
- [Merged results pipelines](https://docs.gitlab.com/ci/pipelines/merged_results_pipelines/) и
  [Merge trains](https://docs.gitlab.com/ci/pipelines/merge_trains/)
- [GitLab CI/CD workflow keyword](https://docs.gitlab.com/ci/yaml/workflow/)
- [Specify when jobs run with rules](https://docs.gitlab.com/ci/jobs/job_rules/)
- [Deprecated keywords](https://docs.gitlab.com/ci/yaml/deprecated_keywords/)
- [Services](https://docs.gitlab.com/ci/services/)
- [Customize pipeline configuration](https://docs.gitlab.com/ci/pipelines/settings/)
