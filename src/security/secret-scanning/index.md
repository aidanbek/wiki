# Secret Scanning

Автоматическое обнаружение секретов, попавших в репозиторий с кодом. Раз закоммиченный секрет считается
скомпрометированным — даже если его потом удалить, он остаётся в истории git.

## Что ищут

- API keys, пароли, сертификаты, credentials БД, OAuth-токены.

## Инструменты

- GitGuardian, TruffleHog, GitHub secret scanning.

## Процесс

- Pre-commit hooks не дают секрету попасть в репозиторий вообще.
- Post-commit: скан истории, алерт при находке, немедленная ротация утёкшего секрета.
- False positives часты (тестовые ключи, плейсхолдеры) — нужен triage.

## Правильный подход

- Не держать секреты в коде и закоммиченных конфигах; продакшен-секреты — в secrets manager (Vault, AWS Secrets
  Manager), см. [secrets-management](../../infrastructure/secrets-management/index.md).
- [Env vars](../../infrastructure/secrets-management/env-variables/index.md) лучше хардкода, но легко утекают
  (логи, дампы, child-процессы) — подходят для несекретной конфигурации.

См. также: [переменные и секреты GitLab CI](../../tools-and-setup/ci-cd/gitlab-ci/variables-and-secrets/index.md)
— secret push protection и pipeline secret detection.
