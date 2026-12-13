# Раннеры и сборка образов

GitLab только планирует джобы; исполняет их GitLab Runner — отдельный процесс, который опрашивает GitLab, забирает
джоб и запускает его через executor. От выбора executor'а и настроек параллелизма зависят скорость пайплайнов,
изоляция между проектами и то, насколько опасен для инфраструктуры чужой `.gitlab-ci.yml`. Сверено с документацией
GitLab и GitLab Runner 19.6.

## Executors

| Executor | Где выполняется джоб | Изоляция | Когда брать |
|---|---|---|---|
| `docker` | контейнер на хосте раннера | контейнер, общий Docker-демон | основной вариант для своих хостов |
| `kubernetes` | под в кластере на каждый джоб | под, квоты и политики кластера | кластер уже есть, нужна эластичность |
| `docker-autoscaler` | контейнер на ВМ, созданной по требованию | ВМ на джоб или на несколько | облако, пиковая нагрузка |
| `instance` | прямо на ВМ, созданной по требованию | ВМ | нужен полный доступ к хосту |
| `shell` | прямо на хосте раннера, от пользователя `gitlab-runner` | никакой | только доверенные проекты и особые задачи |
| `docker+machine` | контейнер на ВМ через Docker Machine | ВМ | не брать: deprecated |

- `docker`, `kubernetes`, `docker-autoscaler`, `instance` развиваются; `shell`, `ssh`, `virtualbox`, `parallels`,
  `custom` — в режиме сопровождения: только критические исправления безопасности.
- `docker+machine` deprecated с 17.5, удаление намечено на GitLab 20.0 (май 2027). Замена — `docker-autoscaler` и
  `instance` на плагинах fleeting (AWS, GCP, Azure).
- `shell` оставляет состояние между джобами: файлы, запущенные процессы, глобально установленные пакеты.
  Воспроизводимости нет, а любой джоб получает права пользователя раннера на хосте.
- На `kubernetes` каждый джоб — под из контейнеров `build`, `helper` и сервисов. Время старта складывается из
  планирования пода и скачивания образов; ресурсы задаются requests и limits в `[runners.kubernetes]` (см.
  [ресурсы в Kubernetes](../../../../infrastructure/containerization/k8s/resources/index.md)).

## config.toml и параллелизм

```toml
concurrent = 12
check_interval = 3
shutdown_timeout = 60
listen_address = ":9252"

[[runners]]
  name = "docker-general"
  url = "https://gitlab.example.com"
  token = "glrt-REDACTED"
  executor = "docker"
  limit = 8
  request_concurrency = 2
  output_limit = 8192
  [runners.docker]
    image = "alpine:3.22"
    privileged = false
    pull_policy = ["if-not-present"]
    allowed_pull_policies = ["always", "if-not-present"]
    volumes = ["/cache"]
    shm_size = 268435456
    memory = "4g"
    cpus = "2"

[[runners]]
  name = "docker-build"
  url = "https://gitlab.example.com"
  token = "glrt-REDACTED"
  executor = "docker"
  limit = 4
  [runners.docker]
    image = "docker:27.4.1-cli"
    privileged = true
    volumes = ["/certs/client", "/cache"]
```

| Параметр | Уровень | По умолчанию | Смысл |
|---|---|---|---|
| `concurrent` | весь процесс | — (0 запрещён) | сколько джобов одновременно по всем `[[runners]]` |
| `limit` | один `[[runners]]` | 0 — без лимита | сколько джобов одновременно у этого раннера |
| `request_concurrency` | один `[[runners]]` | 1 | сколько параллельных запросов за новыми джобами |
| `check_interval` | весь процесс | 3 с | пауза между опросами GitLab |
| `output_limit` | один `[[runners]]` | 4096 КБ | максимальный размер лога джоба |

- Фактический параллелизм — минимум из `concurrent` и суммы `limit`. Классическая ошибка: добавили второй
  `[[runners]]`, а `concurrent` остался 1 — джобы идут строго по одному.
- `concurrent` выбирают от ресурсов хоста: число джобов × (`cpus`, `memory`) не должно превышать машину, иначе
  тесты начинают падать по таймаутам и OOM (код выхода 137).
- При `request_concurrency = 1` раннер запрашивает джобы по одному, и при большом `limit` очередь разбирается
  медленно: джобы висят в `pending` при свободных слотах. Для раннеров с `limit` в десятки значение поднимают.
- `output_limit`: при превышении лог обрезается с `Job's log exceeded limit`. Чинить стоит болтливость скрипта, а
  не лимит.
- `listen_address` включает endpoint метрик Prometheus: `gitlab_runner_jobs`, `gitlab_runner_concurrent`,
  `gitlab_runner_limit`. Сигнал нехватки раннеров — время джоба в очереди, оно же есть в аналитике раннеров GitLab.
- `pull_policy = "always"` (по умолчанию) на каждый джоб ходит в registry за манифестом; `if-not-present` быстрее,
  но на общих раннерах позволяет джобу использовать приватный образ, скачанный чужим проектом.

## Теги, типы и protected runners

- Раннер бывает instance (для всех проектов), group и project. Регистрируется через authentication token
  (`glrt-`), создаваемый в UI или API; registration tokens — legacy, не рекомендованы.
- `tags` джоба — список; раннер берёт джоб, только если у него есть **все** теги. Раннер без «Run untagged jobs»
  берёт только тегированные джобы. Джоб с тегом, которого нет ни у одного раннера, висит в `pending` с пометкой
  `stuck`.
- Теги — способ направить работу: `docker`, `build` (privileged-раннер для сборки образов), `deploy` (раннер с
  доступом в сеть продакшена).
- **Protected runner** берёт джобы только из пайплайнов защищённых веток и тегов. Раннер с сетевым доступом в
  продакшен или с privileged-режимом должен быть protected: иначе любой разработчик запускает на нём произвольный
  код из feature-ветки, просто указав тег.
- С 18.1 MR-пайплайнам можно разрешить доступ к protected-раннерам и переменным отдельной настройкой проекта — при
  условии, что обе ветки MR защищены (подробнее — в [переменных и секретах](../variables-and-secrets/index.md)).
- Максимальный таймаут раннера ограничивает `timeout` джоба сверху (минимум 10 минут).

## Сборка образов

Собрать образ внутри джоба, который сам работает в контейнере, — задача с компромиссами между безопасностью и
удобством.

| Способ | Privileged | Демон | Кэш слоёв | Комментарий |
|---|---|---|---|---|
| Docker-in-Docker (`docker:dind`) | да | свой на джоб | registry или inline | привычный `docker build`, цена — privileged |
| socket binding (`/var/run/docker.sock`) | нет | демон хоста | локальный на хосте | джоб управляет всеми контейнерами хоста |
| BuildKit rootless | нет | нет (daemonless) | registry | рекомендованная замена kaniko |
| Buildah | нет | нет | registry | OCI-образы, rootless, хорош для OpenShift |
| kaniko | нет | нет | registry | оригинальный проект заархивирован |
| shell + Docker на хосте | — | демон хоста | локальный | пользователь в группе `docker` — это root |

### Docker-in-Docker и его цена

```yaml
build_image:
  stage: build
  image: docker:27.4.1-cli
  services:
    - docker:27.4.1-dind
  tags:
    - build
  variables:
    DOCKER_HOST: tcp://docker:2376
    DOCKER_TLS_CERTDIR: "/certs"
    DOCKER_TLS_VERIFY: "1"
    DOCKER_CERT_PATH: "$DOCKER_TLS_CERTDIR/client"
    CACHE_IMAGE: $CI_REGISTRY_IMAGE/cache
  before_script:
    - echo "$CI_REGISTRY_PASSWORD" | docker login -u "$CI_REGISTRY_USER" --password-stdin "$CI_REGISTRY"
    - docker context create ci
    - docker buildx create ci --driver docker-container --use
  script:
    - >
      docker buildx build --push
      --tag "$CI_REGISTRY_IMAGE:$CI_COMMIT_SHA"
      --cache-from "type=registry,ref=$CACHE_IMAGE"
      --cache-to "type=registry,ref=$CACHE_IMAGE,mode=max"
      .
```

- `privileged = true` отключает почти все механизмы изоляции контейнера: джоб может смонтировать диски хоста,
  загрузить модуль ядра, выйти из контейнера. На таком раннере `.gitlab-ci.yml` из любой ветки — это root на хосте.
  Отсюда правила: отдельный раннер только для сборки, protected, по тегу, на выделенной ВМ без доступа в
  продакшен-сеть.
- Каждый джоб получает пустой демон: локального кэша слоёв нет, базовые образы скачиваются заново. Смягчается
  registry-кэшем и зеркалом (`--registry-mirror` в `command` сервиса или Dependency Proxy GitLab).
- Образы `docker` фиксируют по версии: `docker:latest` и `docker:dind` разных версий ломают пайплайн при
  обновлении.
- TLS между клиентом и dind включается общим томом `/certs/client` в `config.toml`; на Kubernetes-executor —
  `emptyDir` и явные `DOCKER_HOST`, `DOCKER_TLS_VERIFY`, `DOCKER_CERT_PATH`.
- Socket binding снимает требование privileged, но даёт джобу демон хоста: он видит и может остановить контейнеры
  других джобов, смонтировать любой каталог хоста, а одинаковые имена контейнеров в параллельных джобах
  конфликтуют. Это не более безопасно, чем privileged.

### BuildKit rootless

```yaml
build_image:
  stage: build
  image:
    name: moby/buildkit:rootless
    entrypoint: [""]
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
  artifacts:
    expire_in: 1 day
    paths:
      - metadata.json
```

- Демона нет: `buildctl-daemonless.sh` поднимает `buildkitd` на время сборки от непривилегированного пользователя.
- `entrypoint: [""]` обязателен — иначе контейнер запустит демон, и джоб провисит до таймаута.
- Аутентификация в registry не настраивается сама: `~/.docker/config.json` пишут вручную.
- На Docker-executor без privileged сборка может упасть с `fork/exec /proc/self/exe: operation not permitted` —
  профиль seccomp раннера блокирует нужные системные вызовы. Решение — свой профиль через `security_opt`
  раннера, но не `seccomp:unconfined`. На Kubernetes мешать может AppArmor.
- `--metadata-file` сохраняет digest собранного образа (`containerimage.digest`) — он нужен для деплоя по digest
  (см. [окружения и деплой](../environments-and-deploy/index.md)).
- Мультиплатформенная сборка: `--opt platform=linux/amd64,linux/arm64`.

### Buildah и kaniko

Buildah собирает OCI-образы без демона: образ `quay.io/buildah/stable`, `STORAGE_DRIVER: vfs`,
`BUILDAH_FORMAT: docker`, затем `buildah login`, `buildah build`, `buildah push`. Драйвер `vfs` не требует
привилегий, но копирует слои целиком — медленнее overlay.

kaniko: репозиторий `GoogleContainerTools/kaniko` заархивирован Google в июне 2025 года и не получает исправлений.
Существуют форки: поддерживаемый Chainguard (только исправления уязвимостей и обновления зависимостей) и
сообщества — `osscontainertools/kaniko`, на который ссылается документация GitLab с оговоркой, что GitLab его не
поддерживает. Для новых пайплайнов GitLab предлагает BuildKit rootless и приводит инструкцию миграции с kaniko.
Существующие джобы на `gcr.io/kaniko-project/executor` продолжают работать, но это замороженный образ без патчей.

### Кэш слоёв

| Вариант | Как | Ограничения |
|---|---|---|
| inline | `--build-arg BUILDKIT_INLINE_CACHE=1` + `--cache-from <образ>` | кэш только финальной стадии; образ нужно сначала `docker pull` |
| registry | `--cache-to type=registry,ref=...,mode=max` + `--cache-from type=registry,ref=...` | нужен драйвер `docker-container` или containerd image store |
| локальный демон | ничего не делать | работает только с socket binding и shell, не с dind |

- `mode=max` сохраняет слои всех стадий multi-stage сборки; `mode=min` (по умолчанию) — только финальной. Для
  Laravel-образа со стадиями `composer install` и сборки фронтенда нужен `max`.
- Кэш слоёв срабатывает, только если Dockerfile упорядочен: сначала `COPY composer.json composer.lock` и
  `composer install`, потом `COPY . .`. Иначе любое изменение кода сбрасывает слой с зависимостями
  (см. [Docker](../../../../infrastructure/containerization/docker/index.md)).
- Кэш-образ растёт: в registry на него вешают cleanup policy или периодически пересоздают тег.
- Несколько источников: `--cache-from` повторяют — например, кэш ветки и кэш default-ветки.

## Типичные ошибки

| Симптом | Причина | Что делать |
|---|---|---|
| джобы в `pending` при свободных раннерах | `concurrent` или `limit` исчерпаны, теги не совпали, раннер protected | проверить теги и лимиты в `config.toml` |
| `This job is stuck because no runners are active with tags` | нет раннера со всеми тегами джоба | поправить теги или «Run untagged jobs» |
| `Cannot connect to the Docker daemon at tcp://docker:2375` | рассинхрон TLS-настроек клиента и dind | `DOCKER_TLS_CERTDIR` и том `/certs/client` |
| тесты падают с кодом 137 | OOM: на хосте больше джобов, чем памяти | снизить `concurrent`, задать `memory` |
| `no space left on device` | Docker-тома кэша и образы копятся на хосте | регулярный `docker system prune`, отдельный диск |
| сборка каждый раз с нуля | dind без registry-кэша, `COPY . .` раньше зависимостей | registry cache, порядок слоёв |
| `ERROR: Job failed: failed to pull image` | pull policy, нет доступа к приватному образу | `allowed_pull_policies`, job token allowlist |

## Чек-лист

- Executor выбран осознанно; `shell` и `docker+machine` в новых инсталляциях не используются.
- `concurrent`, `limit`, `memory` и `cpus` согласованы с ресурсами хоста.
- Privileged-раннер выделен, protected и доступен только по тегу; общие раннеры — без privileged.
- Раннеры с доступом в продакшен — protected.
- Сборка образов использует registry-кэш; Dockerfile упорядочен под кэш слоёв.
- kaniko из архивного репозитория заменён или запланирован к замене.
- Метрики раннеров собираются, время ожидания в очереди видно на дашборде.

## Источники

- [GitLab Runner executors](https://docs.gitlab.com/runner/executors/)
- [Docker Machine executor (deprecated)](https://docs.gitlab.com/runner/executors/docker_machine/)
- [GitLab Runner advanced configuration](https://docs.gitlab.com/runner/configuration/advanced-configuration/)
- [Configuring runners](https://docs.gitlab.com/ci/runners/configure_runners/)
- [Use Docker to build Docker images](https://docs.gitlab.com/ci/docker/using_docker_build/)
- [Use Docker-in-Docker](https://docs.gitlab.com/ci/docker/docker_in_docker/)
- [Use BuildKit to build Docker images](https://docs.gitlab.com/ci/docker/using_buildkit/)
- [Docker layer caching](https://docs.gitlab.com/ci/docker/docker_layer_caching/)
- [Use kaniko to build Docker images](https://docs.gitlab.com/ci/docker/using_kaniko/)
- [Chainguard: Fork Yeah, We're Bringing Kaniko Back](https://www.chainguard.dev/unchained/fork-yeah-were-bringing-kaniko-back)
