# Окружения и деплой

Джоб становится деплоем, когда у него появляется ключ `environment`: GitLab заводит запись о развёртывании, знает,
какой коммит где работает, умеет ограничивать, кто и когда может выкатывать, и считает по этим записям
DORA-метрики. Ниже — как из одного образа получить выкат на stage и prod, как не дать двум пайплайнам выкатываться
одновременно и когда пайплайну вообще не стоит ходить в кластер. Сверено с документацией GitLab 19.6.

## environment

```yaml
deploy_staging:
  stage: deploy
  environment:
    name: staging
    url: https://staging.example.com
    deployment_tier: staging
    kubernetes:
      agent: platform/k8s-agents:staging
  resource_group: staging
  script:
    - ./ci/deploy.sh staging

review:
  stage: deploy
  environment:
    name: review/$CI_COMMIT_REF_SLUG
    url: https://$CI_ENVIRONMENT_SLUG.review.example.com
    on_stop: stop_review
    auto_stop_in: 2 days
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
  script:
    - ./ci/deploy-review.sh "$CI_ENVIRONMENT_SLUG"

stop_review:
  stage: deploy
  variables:
    GIT_STRATEGY: none
  environment:
    name: review/$CI_COMMIT_REF_SLUG
    action: stop
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
      when: manual
      allow_failure: true
  script:
    - helm uninstall "review-$CI_ENVIRONMENT_SLUG" --namespace review --kube-context "$KUBE_CONTEXT"
```

- **Статические** окружения (`staging`, `production`) живут постоянно; **динамические** создаются с именем из
  переменных (`review/$CI_COMMIT_REF_SLUG`) и останавливаются.
- `action`: `start` (по умолчанию) — создать развёртывание; `stop` — остановить окружение; `prepare`, `verify`,
  `access` — джоб работает с окружением и получает его переменные, но развёртывание не создаётся.
- `deployment_tier`: `production`, `staging`, `testing`, `development`, `other`. Без него GitLab угадывает уровень
  по имени (`prod`, `live` → production; `stag`, `pre`, `demo` → staging; `review`, `dev` → development). По tier
  выбираются развёртывания для DORA и работают групповые protected environments — задавай его явно, если имя
  окружения нестандартное. У существующего окружения tier из YAML не обновляется.
- `url` показывается в MR и на странице окружения; `CI_ENVIRONMENT_SLUG` — DNS-безопасное имя, до 24 символов.
- `kubernetes:agent` (с 17.6) привязывает окружение к агенту — в UI появляется дашборд подов; `dashboard:namespace`
  и `dashboard:flux_resource_path` (с 18.4) показывают состояние namespace и Flux-ресурса.

**Review apps.** Окружение на каждый MR с автоматической уборкой:

- `on_stop` называет джоб с `action: stop`. Он обязан быть в том же пайплайне и иметь те же `rules`, иначе
  остановка не сработает. `GIT_STRATEGY: none` — ветка к моменту остановки может быть уже удалена.
- GitLab останавливает окружение сам при удалении ветки и при merge MR; `auto_stop_in` — страховка для брошенных
  MR. Фоновый процесс остановки запускается раз в час, точности до минут не жди.
- Стоимость review apps — в данных и зависимостях: каждому окружению нужны БД, очереди, поиск. Рабочие варианты —
  общий stage-контур зависимостей с отдельной схемой БД или сидированная БД в том же namespace.
- С 19.5 в UI есть Force stop: окружение останавливается без запуска `on_stop`, ресурсы убирают вручную.

## Очерёдность: resource_group и устаревшие деплои

```yaml
deploy_production:
  stage: deploy
  environment:
    name: production
    url: https://example.com
  resource_group: production
  interruptible: false
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
      when: manual
  manual_confirmation: "Выкатить $CI_COMMIT_SHORT_SHA в production?"
  script:
    - ./ci/deploy.sh production
```

- `resource_group` — мьютекс на уровне проекта: одновременно выполняется один джоб группы, остальные ждут в статусе
  `waiting for resource`. Без него два пайплайна могут параллельно запустить `helm upgrade` одного релиза.
- Режим обработки очереди меняется только через API: `unordered` (по умолчанию — кто первым освободился),
  `oldest_first`, `newest_first`, `newest_ready_first`. Для деплоя логичен `newest_first` вместе с запретом
  устаревших деплоев: выкатывается самый свежий, остальные отбрасываются.
- **Prevent outdated deployment jobs** (Settings → CI/CD → General pipelines) не даёт более старому джобу
  перезаписать более новое развёртывание: он падает с `The deployment job is older than the latest deployment`.
  «Старше» определяется временем старта джоба, а не датой коммита. Исключение — ретрай для отката, он разрешён
  по умолчанию.
- `interruptible: false` — деплой нельзя отменять новым коммитом на середине.

## Кто может выкатывать

| Механизм | Что ограничивает | Лицензия |
|---|---|---|
| `when: manual` | запуск только по кнопке; нажать может любой, кто вправе запускать джоб | Free |
| protected branch | кто может влить код, из которого собирается деплой | Free |
| protected environment | кто может запускать джобы деплоя в окружение (роли, группы, пользователи) | Premium |
| deployment approvals | сколько и чьих одобрений нужно до запуска | Premium |
| protected-переменные и protected-раннеры | где доступны продакшен-секреты и сеть | Free |

- В Free `when: manual` в пайплайне default-ветки — не контроль доступа: кнопку нажмёт любой Developer, которому
  разрешён merge. Реальную границу дают protected branch + protected-переменные + protected-раннер.
- **Protected environment**: джоб деплоя, запущенный пользователем не из списка Allowed to deploy, падает. На
  уровне группы правило задаётся по tier (`production`) и наследуется проектами без права переопределить; если
  правила есть и в группе, и в проекте — пользователь должен проходить оба.
- **Approvals**: джоб в защищённое окружение блокируется до набора одобрений. Одобрение не запускает джоб — после
  него деплой стартуют отдельно. Запустивший пайплайн по умолчанию не может одобрить сам себя. `when: manual` при
  этом не обязателен.
- Самая строгая схема — отдельный проект деплоя с multi-project пайплайном: у разработчиков сервиса нет роли
  Maintainer там, где лежат продакшен-секреты (см.
  [переиспользование конфигурации](../config-reuse/index.md)).

## Build once, deploy many

Образ собирается один раз из коммита и без пересборки проходит stage и prod; различия окружений — только
конфигурация (ConfigMap, Secret, values). Пересборка под окружение означает, что в prod едет не то, что
тестировали.

```yaml
build_image:
  stage: build
  image:
    name: moby/buildkit:rootless
    entrypoint: [""]
  script:
    - ./ci/buildkit.sh "$CI_REGISTRY_IMAGE:$CI_COMMIT_SHA" metadata.json
    - ./ci/image-digest.sh metadata.json > build.env
  artifacts:
    reports:
      dotenv: build.env

.deploy:
  stage: deploy
  image: registry.example.com/platform/helm:4
  needs:
    - job: build_image
      artifacts: true
  script:
    - >
      helm upgrade --install "$RELEASE" ./deploy/chart
      --kube-context "$KUBE_CONTEXT"
      --namespace "$NAMESPACE"
      --values "deploy/values/$CI_ENVIRONMENT_NAME.yaml"
      --set image.repository="$CI_REGISTRY_IMAGE"
      --set image.digest="$IMAGE_DIGEST"
      --set-string podAnnotations.commit="$CI_COMMIT_SHA"
      --wait --timeout 10m --rollback-on-failure

deploy_staging:
  extends: .deploy
  variables:
    RELEASE: api
    NAMESPACE: shop-staging
    KUBE_CONTEXT: platform/k8s-agents:staging
  environment:
    name: staging
  resource_group: staging
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

Скрипт `ci/buildkit.sh` оборачивает вызов `buildctl-daemonless.sh` с `--metadata-file` (полная команда — в
[сборке образов](../runners-and-image-builds/index.md)), `ci/image-digest.sh` достаёт из `metadata.json` поле
`containerimage.digest` и печатает строку `IMAGE_DIGEST=sha256:...`. Через `dotenv`-отчёт она становится переменной
джобов деплоя.

**Версионирование образов.**

- Тег по SHA коммита (`$CI_COMMIT_SHA`) однозначно связывает образ с кодом и пайплайном. `latest` и тег по имени
  ветки — подвижные: что именно запущено, по ним не узнать, а `imagePullPolicy: IfNotPresent` с подвижным тегом
  даёт разные версии на разных нодах.
- Тег можно перезаписать; digest (`repo@sha256:...`) — нет. Деплой по digest гарантирует, что prod получит тот же
  байт-в-байт образ, что прошёл stage, даже если тег кто-то переложил. Digest передаётся между джобами через
  `dotenv`-отчёт.
- Релизный тег (`1.14.0`) навешивают на уже собранный образ, а не пересобирают: `crane tag` или
  `docker buildx imagetools create`.
- Защита тегов registry (protected container tags) запрещает перезапись и удаление релизных тегов; cleanup policy
  удаляет старые SHA-теги, но должна сохранять образы, которые ещё работают или нужны для отката.

**Продвижение.** Два рабочих варианта: (1) один пайплайн default-ветки — автоматически на stage, вручную на prod
(prod-джоб в `needs` имеет stage-джоб); (2) пайплайн по тегу релиза, который берёт образ коммита и выкатывает его.
В обоих деплой использует образ, собранный джобом того же коммита.

## Откат

- **Кнопка Rollback / Re-deploy** на странице окружения перезапускает джоб прошлого успешного развёртывания — со
  старым коммитом и его `.gitlab-ci.yml`. Сработает, если образ ещё есть в registry, а артефакты джоба сборки не
  истекли (digest в `dotenv`): `expire_in` сборки должен покрывать окно отката.
- **`helm rollback <release> <revision>`** быстрее и не зависит от GitLab, но запись о развёртывании в GitLab
  расходится с реальностью — после этого первым делом повторяют откат через пайплайн или revert.
- **Revert-коммит** — самый честный путь: история, пайплайн и окружение согласованы; цена — полный цикл пайплайна.
- **Auto rollback** (Ultimate) перевыкатывает последнее успешное развёртывание по критическому алерту.
- Откат кода не откатывает схему БД: миграции должны быть обратно совместимы с предыдущей версией приложения (см.
  [откат](../../../../infrastructure/deployment/rollback/index.md) и
  [zero-downtime migrations](../../../../databases/migrations/zero-downtime/index.md)).

### Откат или roll-forward

Roll-forward — исправление новым релизом вместо возврата старого. Выбор делают по тому, что релиз уже успел
изменить за пределами кода:

| Условие | Откат | Roll-forward |
|---|---|---|
| миграций нет или они только расширяют схему (expand) | да: старый код работает на новой схеме | не обязателен |
| миграция разрушительная: удалена колонка, сменён тип, данные перенесены | нет: старому коду нечего читать | да |
| новая версия уже записала данные, которые старая не понимает (новый статус, формат JSON, значение enum) | нет, пока старый код не научен их читать | да, либо откат вместе с починкой данных |
| в шину ушли события новой схемы, потребители их обработали | не отменяет уже отправленного | да, плюс компенсирующие события |
| причина неизвестна, пользователи видят ошибки | да: сначала вернуть сервис, потом разбираться | нет |
| причина понятна, исправление в одну-две строки, пайплайн короче времени разбора | возможен | да |
| изменение под feature flag | не нужен: выключить флаг | не нужен |
| предыдущего образа нет в registry, истёк `dotenv` с digest | невозможен | да |

- По умолчанию — откат: он возвращает известное рабочее состояние и не требует писать код во время инцидента.
  Roll-forward выбирают, когда откат невозможен или опаснее самой поломки.
- Время считают целиком: Re-deploy прошлого развёртывания — один джоб, roll-forward — полный пайплайн с проверками
  и сборкой. Если пайплайн идёт 25 минут, «быстрый фикс» быстрым не будет; пропуск проверок ради скорости — способ
  получить второй инцидент.
- Откат остаётся возможным, пока релизы следуют expand → migrate → contract: разрушительная часть миграции
  уезжает в отдельный релиз, когда прошлая версия кода уже не понадобится.
- Решение принимают до выката, а не во время инцидента: в описании релиза с миграцией данных прямо пишут «откат
  невозможен после шага N, план — roll-forward».

Сам способ выката подов (rolling, blue-green, canary) задаётся манифестами и контроллером, а не пайплайном — см.
[стратегии деплоя](../../../../infrastructure/deployment/strategies/index.md).

## Деплой в Kubernetes: push или pull

**Push: джоб выполняет `helm upgrade` через GitLab agent for Kubernetes.** Агент (`agentk`) ставится в кластер и сам
держит исходящее соединение с GitLab; джобы получают `KUBECONFIG` с контекстом вида `путь/к/проекту:имя-агента`.
Кластеру не нужен публичный API, а в переменных CI нет kubeconfig с долгоживущим токеном.

```yaml
ci_access:
  projects:
    - id: shop/api
      protected_branches_only: true
      environments:
        - staging
        - production
      access_as:
        ci_job: {}
  groups:
    - id: shop/tools
      environments:
        - review/*
```

- Файл — `.gitlab/agents/<имя>/config.yaml` в проекте конфигурации агента. `ci_access` перечисляет проекты и
  группы, которым выдан доступ; `environments` сужает его до джобов с подходящим `environment`.
- `protected_branches_only` (self-managed) пускает только джобы защищённых веток; `access_as` (Premium) включает
  имперсонацию — права в кластере получает не агент целиком, а идентичность джоба, ограниченная RBAC.
- По умолчанию джоб действует с правами service account агента. Если агент установлен с `cluster-admin`, любой
  авторизованный проект — администратор кластера.

**Pull: GitOps.** В кластере работает Flux (его GitLab рекомендует для GitOps) или Argo CD; пайплайн в кластер не
ходит, а меняет желаемое состояние — коммитит новый digest в репозиторий манифестов или публикует OCI-артефакт,
оператор сам приводит кластер к нему. Агент GitLab при этом дополняет Flux: сообщает о push'ах, чтобы reconcile не
ждал интервала, и показывает состояние в UI.

| Критерий | Push (`helm upgrade` из джоба) | Pull (Flux, Argo CD) |
|---|---|---|
| доступ к кластеру | у CI (через агента) | только у оператора внутри кластера |
| результат деплоя в пайплайне | сразу: джоб красный или зелёный | нужен обратный канал (уведомления Flux, ожидание в джобе) |
| дрейф и ручные правки | не замечаются до следующего деплоя | оператор исправляет или сигналит |
| порядок шагов (миграции, smoke-тесты) | естественный — шаги джоба | хуки, зависимости Kustomization, отдельные джобы |
| много кластеров | джоб на кластер | один репозиторий манифестов на все |
| порог входа | низкий | выше: оператор, репозиторий манифестов, секреты в Git |
| записи deployments для DORA | создаются сами | через Deployments API или джоб с `environment` |

Push разумен для одного-двух кластеров и команды, которой важен понятный линейный пайплайн. Pull окупается, когда
кластеров много, нужен аудит состояния через Git и нельзя давать CI права на запись в кластер. Общая картина — в
[GitOps](../../../../infrastructure-as-code/gitops/index.md) и
[Helm](../../../../infrastructure-as-code/helm/index.md).

## Terraform и OpenTofu state

GitLab хранит state как HTTP-backend проекта: адрес
`https://<host>/api/v4/projects/<id>/terraform/state/<имя>`, блокировки, версии и шифрование на стороне GitLab,
доступно на Free. Читать state могут Developer, блокировать и писать — Maintainer. В джобах аутентификация идёт по
`CI_JOB_TOKEN`; готовый пайплайн (`validate`, `plan`, ручной `apply`) даёт компонент `components/opentofu`. State
содержит секреты в открытом виде — доступ к проекту с ним равен доступу к инфраструктуре (см.
[Terraform](../../../../infrastructure-as-code/terraform/index.md)).

**Backend.** В коде остаётся пустой блок, параметры приходят из окружения джоба — так один и тот же код работает
с разными state (`staging`, `production`) и локально:

```hcl
terraform {
  backend "http" {
  }
}
```

```yaml
variables:
  TF_STATE_NAME: production
  TF_HTTP_ADDRESS: ${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/terraform/state/${TF_STATE_NAME}
  TF_HTTP_LOCK_ADDRESS: ${TF_HTTP_ADDRESS}/lock
  TF_HTTP_UNLOCK_ADDRESS: ${TF_HTTP_ADDRESS}/lock
  TF_HTTP_LOCK_METHOD: POST
  TF_HTTP_UNLOCK_METHOD: DELETE
  TF_HTTP_USERNAME: gitlab-ci-token
  TF_HTTP_PASSWORD: ${CI_JOB_TOKEN}
  TF_HTTP_RETRY_WAIT_MIN: "5"
```

- Блокировка — отдельный адрес `<state>/lock` с методами `POST` и `DELETE`; без `lock_address` два пайплайна могут
  писать state одновременно. Джобам `plan` и `apply` одного state дают общий `resource_group`.
- Те же параметры можно передать через `tofu init -backend-config=address=...`; локально вместо `CI_JOB_TOKEN` —
  personal access token.
- Компонент `components/opentofu` (`validate-plan-apply`) делает то же через обёртку `gitlab-tofu`: имя state
  задаётся input'ом `state_name`.

**Plan как артефакт MR.** Ревью инфраструктурного MR — это ревью плана, а не диффа HCL. Джоб `plan` сохраняет
бинарный план для `apply` и отдаёт GitLab сводку, которую виджет MR показывает как «N to add, N to change,
N to delete»:

```yaml
plan:
  stage: build
  resource_group: tofu/$TF_STATE_NAME
  script:
    - tofu init
    - tofu plan -out=plan.cache
    - >
      tofu show -json plan.cache
      | jq -r '([.resource_changes[]?.change.actions?] | flatten)
      | {"create": (map(select(. == "create")) | length),
      "update": (map(select(. == "update")) | length),
      "delete": (map(select(. == "delete")) | length)}'
      > plan.json
  artifacts:
    access: developer
    expire_in: 7 days
    paths:
      - plan.cache
    reports:
      terraform: plan.json

apply:
  stage: deploy
  resource_group: tofu/$TF_STATE_NAME
  environment:
    name: production
  needs:
    - job: plan
      artifacts: true
  script:
    - tofu init
    - tofu apply plan.cache
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
      when: manual
```

- Отчёт `artifacts:reports:terraform` — JSON с числом `create`/`update`/`delete`; подробности виджет не показывает,
  а ведёт в лог джоба. Доступно на Free.
- `apply` получает тот же `plan.cache`, который смотрели на ревью: применяется ровно показанное. Если state с тех
  пор изменился, OpenTofu откажется применять устаревший план — это защита, а не поломка: план пересоздают.
- Файл плана содержит значения переменных и атрибутов, включая секреты. Поэтому `artifacts:access` ограничен,
  срок жизни короткий, а проект не публичный. С 19.5 виджет показывает только те отчёты, которые пользователь
  вправе скачать.
- План в MR-пайплайне и план в пайплайне default-ветки — разные планы: первый для ревью, второй для `apply`.
  Применять артефакт из MR-пайплайна после merge нельзя — state мог уйти вперёд.

## DORA-метрики из пайплайна

| Метрика | Что должно быть в пайплайне |
|---|---|
| deployment frequency | джоб с `environment` уровня production; считается число успешных развёртываний в день |
| lead time for changes | MR влит в ветку, из которой идёт деплой; GitLab берёт время от merge до успешного деплоя в production |
| change failure rate | инциденты GitLab (или алерты внешней системы), делённые на число развёртываний в production |
| time to restore service | время, которое инциденты были открыты |

- Встроенные DORA-метрики GitLab доступны только на Ultimate (Value Streams Dashboard, CI/CD analytics, API
  `/dora/metrics`). На Free и Premium те же числа считают сами по Deployments API и данным MR.
- Источник правды — записи deployments. Нет `environment` у джоба деплоя, tier определился как `other`, деплой
  делает GitOps-оператор без записи через Deployments API — метрики пусты или врут.
- Lead time в GitLab — от merge до деплоя, без времени разработки и ревью; ручной prod-джоб, который нажимают раз в
  неделю, виден в этой метрике напрямую.
- Каждый ретрай и каждый откат — отдельное развёртывание и завышает частоту.

Определения, уровни и ловушки интерпретации — на странице
[DORA-метрик](../../../../operational-excellence/dora-metrics/index.md).

## Чек-лист

- У каждого джоба деплоя есть `environment` с явным `deployment_tier`, `resource_group` и `interruptible: false`.
- Включён Prevent outdated deployment jobs.
- Образ собирается один раз, деплой идёт по SHA-тегу или digest; `latest` в манифестах нет.
- Срок жизни образов и артефактов сборки покрывает окно отката; откат отрепетирован.
- Продакшен-секреты и раннеры protected; production — protected environment там, где позволяет лицензия.
- Права агента в кластере ограничены namespace'ами приложения, `ci_access` перечисляет конкретные проекты.
- У review apps есть `on_stop` и `auto_stop_in`.

## Источники

- [Environments](https://docs.gitlab.com/ci/environments/)
- [Deployment safety](https://docs.gitlab.com/ci/environments/deployment_safety/)
- [Protected environments](https://docs.gitlab.com/ci/environments/protected_environments/) и
  [Deployment approvals](https://docs.gitlab.com/ci/environments/deployment_approvals/)
- [Resource group](https://docs.gitlab.com/ci/resource_groups/)
- [Using GitLab CI/CD with a Kubernetes cluster](https://docs.gitlab.com/user/clusters/agent/ci_cd_workflow/)
- [Using GitOps with a Kubernetes cluster](https://docs.gitlab.com/user/clusters/agent/gitops/)
- [GitLab-managed Terraform/OpenTofu state](https://docs.gitlab.com/user/infrastructure/iac/terraform_state/)
- [OpenTofu integration in merge requests](https://docs.gitlab.com/user/infrastructure/iac/mr_integration/)
- [OpenTofu CI/CD component](https://gitlab.com/components/opentofu)
- [DORA metrics](https://docs.gitlab.com/user/analytics/dora_metrics/)
- [CI/CD YAML syntax reference: environment, resource_group](https://docs.gitlab.com/ci/yaml/)
