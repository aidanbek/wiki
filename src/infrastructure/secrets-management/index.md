# Secrets Management

Безопасное хранение, доставка и обновление чувствительных данных: паролей, API-ключей, токенов, сертификатов. Цель —
чтобы секрет не лежал в коде и репозитории, не светился в логах и мог быть отозван и заменён без переписывания
приложения.

## Разделы

- [Env-Variables](env-variables/index.md) — простейший способ передачи конфигурации и секретов через окружение.
- [Encryption](encryption/index.md) — шифрование данных at-rest и in-transit.
- [Vault](vault/index.md) — политики, временные пароли к PostgreSQL, журнал.
- [Rotation](rotation/index.md) — замена без простоя: две роли, порядок при утечке.

## Принципы

- Никогда не хранить секреты в коде/репозитории — даже в приватном.
- Least privilege: каждому сервису — только нужные ему секреты и доступы.
- Секреты должны быть ротируемы и отзываемы; утёкший ключ нужно уметь сменить быстро (см. [rotation](rotation/index.md)).

## См. также

- [Kubernetes configuration](../containerization/k8s/configuration/index.md) — ConfigMap и Secret, почему Secret
  не шифрование и что ставят поверх.
- [Переменные и секреты GitLab CI](../../tools-and-setup/ci-cd/gitlab-ci/variables-and-secrets/index.md) —
  protected и masked переменные, `id_tokens` (OIDC), job token.
