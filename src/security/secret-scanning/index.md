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

- Хранить секреты в secrets manager (Vault, AWS Secrets Manager), а не в env vars или конфигах (см.
  [secrets-management](../../infrastructure/secrets-management/index.md)).
