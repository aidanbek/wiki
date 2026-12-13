# GitLab CI

Встроенный в GitLab CI/CD: пайплайн описывается файлом `.gitlab-ci.yml` в репозитории, планируется самим GitLab и
исполняется раннерами. Репозиторий, пайплайны, container и package registry, окружения и записи о деплоях живут в
одной системе — поэтому из пайплайна доступны и MR-виджеты с отчётами тестов, и история развёртываний, и
DORA-метрики.

Актуальная версия на декабрь 2026 — GitLab 19.6 (вышла 19 ноября 2026); 19.7 в момент сверки значилась на
docs.gitlab.com как upcoming. Подстраницы сверены с документацией GitLab и GitLab Runner 19.6; номера версий, в
которых поведение менялось, указаны в тексте. Примеры проверены на синтаксис, на живом инстансе не запускались.

## Подстраницы

- [Структура пайплайна](pipeline-structure/index.md) — типы пайплайнов (branch, MR, merged results, merge trains,
  tag, schedule), `stages` и `needs`, `rules`, `workflow:rules` и дубли пайплайнов, `interruptible` и auto-cancel,
  `services`, `parallel`, `retry`, `timeout`.
- [Переиспользование конфигурации](config-reuse/index.md) — `default`, `extends`, `!reference`, якоря, `include`,
  `spec:inputs`, CI/CD components и catalog, parent-child и multi-project пайплайны.
- [Кэш и артефакты](cache-and-artifacts/index.md) — ключи кэша и fallback, `policy`, где кэш лежит физически,
  кэш Composer, `artifacts:reports`, `expire_in`, `dependencies` против `needs:artifacts`.
- [Раннеры и сборка образов](runners-and-image-builds/index.md) — executors, `config.toml` и параллелизм, теги и
  protected runners, Docker-in-Docker и его цена, BuildKit rootless, Buildah, статус kaniko, кэш слоёв.
- [Окружения и деплой](environments-and-deploy/index.md) — `environment`, review apps, `resource_group`,
  protected environments и approvals, build once / deploy many, откат, push против GitOps, Terraform state,
  связь с DORA.
- [Переменные и секреты](variables-and-secrets/index.md) — приоритет переменных, protected / masked / file,
  `CI_JOB_TOKEN` и allowlist, `id_tokens` (OIDC), обнаружение секретов.
- [Пайплайн Laravel-сервиса и Composer-пакета](laravel-pipeline/index.md) — два цельных `.gitlab-ci.yml`,
  оптимизация времени, отладка, типичные ошибки.

## С чего начать

| Симптом или задача | Куда смотреть |
|---|---|
| на один push создаются два пайплайна | [pipeline-structure](pipeline-structure/index.md): `workflow:rules` |
| джоб не попал в пайплайн или пайплайн не создался | [pipeline-structure](pipeline-structure/index.md): `rules`; [отладка](laravel-pipeline/index.md) |
| быстрые джобы ждут медленных | [pipeline-structure](pipeline-structure/index.md): `needs` |
| `.gitlab-ci.yml` копируется между репозиториями | [config-reuse](config-reuse/index.md): `include`, components |
| потомок через `extends` потерял `script` | [config-reuse](config-reuse/index.md): правила слияния |
| кэш то есть, то нет; `composer install` качает всё заново | [cache-and-artifacts](cache-and-artifacts/index.md) |
| джоб долго скачивает артефакты, хранилище растёт | [cache-and-artifacts](cache-and-artifacts/index.md): `dependencies`, `expire_in` |
| джобы висят в `pending` | [runners-and-image-builds](runners-and-image-builds/index.md): `concurrent`, теги |
| нужно собирать образы без privileged | [runners-and-image-builds](runners-and-image-builds/index.md): BuildKit rootless |
| два деплоя идут одновременно, старый перезаписал новый | [environments-and-deploy](environments-and-deploy/index.md): `resource_group` |
| нужно откатить релиз | [environments-and-deploy](environments-and-deploy/index.md): откат |
| переменная пуста в MR-пайплайне | [variables-and-secrets](variables-and-secrets/index.md): protected |
| `403` по `CI_JOB_TOKEN` к соседнему проекту | [variables-and-secrets](variables-and-secrets/index.md): allowlist |
| в переменных лежат долгоживущие токены облака или Vault | [variables-and-secrets](variables-and-secrets/index.md): `id_tokens` |
| нужен пайплайн для нового сервиса или пакета | [laravel-pipeline](laravel-pipeline/index.md) |
| пайплайн идёт слишком долго | [laravel-pipeline](laravel-pipeline/index.md): оптимизация |

## Особенности, которые определяют работу с GitLab CI

- Конфигурация пайплайна лежит в той же ветке, что и код: кто может запушить ветку, тот может выполнить
  произвольный скрипт на раннере. Вся модель безопасности строится на protected branches, protected-переменных и
  protected-раннерах.
- Условия запуска — `rules` и `workflow:rules`; `only`/`except` — deprecated: работают, но не развиваются.
- Порядок по умолчанию — стадии; `needs` превращает пайплайн в DAG. Пайплайн создаётся целиком в момент события:
  набор джобов нельзя изменить на ходу, только через динамический дочерний пайплайн.
- Кэш — необязательная оптимизация, привязанная к раннеру; артефакты — гарантированная передача файлов через
  GitLab. Джоб обязан работать без кэша.
- Деплоем джоб делает ключ `environment`: по записям о развёртываниях работают откат, защита окружений и
  DORA-метрики.
- Многое зависит от лицензии: merged results, merge trains, protected environments, approvals, ключ `secrets` —
  Premium; встроенные DORA-метрики, secret push protection, дашборды безопасности — Ultimate.
- Раннеры — своя инфраструктура с собственными версиями и настройками: поведение джоба определяет не только
  YAML, но и `config.toml`.
- Конфигурация специфична для GitLab: переезд на другой CI означает переписывание пайплайнов; скрипты, вынесенные
  из YAML в репозиторий (`ci/*.sh`, `composer`-скрипты), снижают эту цену и запускаются локально.

## Заметные изменения последних версий

| Версия | Что изменилось |
|---|---|
| 17.0 | CI/CD components и catalog — GA; удалены `CI_JOB_JWT`, `CI_JOB_JWT_V1`, `CI_JOB_JWT_V2` (замена — `id_tokens`) |
| 17.5 | Docker Machine executor объявлен deprecated, удаление намечено на 20.0 |
| 17.6 | «Masked and hidden» переменные — GA; `environment:kubernetes:agent` |
| 18.0 | job token allowlist включён по умолчанию для всех проектов |
| 18.1 | настройка доступа MR-пайплайнов к protected-переменным и раннерам |
| 18.2 | `trigger:strategy: mirror` |
| 18.3 | fine-grained permissions для job token — GA; новые переменные по умолчанию masked |
| 18.7 | `spec:inputs:rules`, `spec:component` — GA |
| 19.0 | GitLab Secrets Manager в ключе `secrets`; лимит параллельных пайплайнов merge train настраивается |
| 19.1 | `retry:when`: `stuck_or_timeout_failure` и `job_execution_timeout` — deprecated |
| 19.3 | принудительные merge trains — GA |

## См. также

- [CI/CD](../index.md) — общие понятия; соседи: [GitHub Actions](../github-actions/index.md),
  [Jenkins](../jenkins/index.md).
- [Deployment](../../../infrastructure/deployment/index.md) — стратегии выката и откат.
- [DORA-метрики](../../../operational-excellence/dora-metrics/index.md) — что измерять по данным пайплайна.
- [Supply chain security](../../../security/supply-chain/index.md) — зависимости, образы, подпись артефактов.

## Источники

- [GitLab releases](https://docs.gitlab.com/releases/) и
  [GitLab 19.6 release notes](https://docs.gitlab.com/releases/19/gitlab-19-6-released/)
- [CI/CD YAML syntax reference](https://docs.gitlab.com/ci/yaml/)
- [Deprecated keywords](https://docs.gitlab.com/ci/yaml/deprecated_keywords/)
- [Deprecations and removals by version](https://docs.gitlab.com/update/deprecations/)
- [GitLab Runner](https://docs.gitlab.com/runner/)
