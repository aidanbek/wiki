# Deployment

Доставка новых версий приложения в продакшен — желательно без простоя и с возможностью быстро откатиться. Раздел про то,
как переключать трафик между версиями так, чтобы пользователь не заметил выкладку, а ошибки ловились рано.

## Разделы

- [Strategies](strategies/index.md) — стратегии выката: blue-green, canary, rolling, zero-downtime.
- [Laravel](laravel/index.md) — порядок шагов, кэш конфигурации, миграции, задачи в очереди, воркеры.
- [Rollback](rollback/index.md) — быстрый возврат к предыдущей версии при проблемах.

## Базовые требования

- Health checks: система должна сама определять, здорова ли новая версия.
- Graceful shutdown и connection draining: старые инстансы дослуживают текущие запросы перед выключением.
- Обратная совместимость БД: миграции должны работать и со старой, и с новой версией кода одновременно
  (см. [zero-downtime migrations](../../databases/migrations/zero-downtime/index.md)).

## Принцип

- Выкатывай постепенно и наблюдай за метриками — чем раньше замечен сбой, тем меньше задетых пользователей.
- Откат должен быть быстрым и заранее отрепетированным;
  [feature flags](../../tools-and-setup/configuration-management/feature-flags/index.md) позволяют «откатить»
  поведение без редеплоя.

## См. также

- [GitOps](../../infrastructure-as-code/gitops/index.md) — доставка через Git: деплой = merge, откат = revert.
- [Окружения и деплой в GitLab CI](../../tools-and-setup/ci-cd/gitlab-ci/environments-and-deploy/index.md) —
  `environment`, `resource_group`, продвижение одного образа по средам.
