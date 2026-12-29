# HashiCorp Vault

Хранит секреты, выдаёт их по правилам и записывает каждое обращение. Главное отличие от «зашифрованного файла» — он умеет
создавать временный пароль к базе для каждого пода и сам его удалять.

## Нужен ли он

| Ситуация | Достаточно |
|---|---|
| Один кластер, десяток секретов | SOPS или Sealed Secrets в Git |
| Всё в одном облаке | менеджер секретов облака и External Secrets |
| Нужны временные пароли, журнал обращений, несколько площадок | Vault |

Vault — ещё одна критичная система: упал — новые поды не стартуют. Меньше трёх узлов и без человека, который его знает, его
не ставят. Открытая ветка с тем же API — OpenBao.

## Запечатан

После каждого запуска Vault не может прочитать свои данные, пока не соберёт ключ.

```bash
vault operator init -key-shares=5 -key-threshold=3
vault operator unseal
vault status
```

```text
Sealed             true
Unseal Progress    1/2
Sealed             false
```

- Части ключа хранят у разных людей. Потеряли больше допустимого — данные не вернуть.
- Рестарт пода ночью означает звонок людям. Поэтому в работе включают **auto-unseal**: ключ хранит облачный KMS или другой
  Vault. Цена — зависимость: удалили ключ в KMS, и Vault не откроется.
- Начальный root-токен после настройки отзывают.

## Кто пришёл

| Способ | Для кого | Чем доказывает |
|---|---|---|
| Kubernetes | поды | токен ServiceAccount |
| JWT/OIDC | [GitLab CI](../../../tools-and-setup/ci-cd/gitlab-ci/variables-and-secrets/index.md), люди через SSO | подписанный токен |
| AppRole | серверы вне кластера | `role_id` и `secret_id` |

AppRole оставляет вопрос «где хранить `secret_id`», поэтому его делают одноразовым. В опыте с `secret_id_num_uses=1` второй
вход получил `invalid role or secret ID`: если первым вошёл не ты, это сразу видно.

## Что разрешено

```hcl
path "secret/data/shop/*" {
  capabilities = ["read"]
}

path "database/creds/shop-app" {
  capabilities = ["read"]
}
```

Всё остальное запрещено. Токен с этой политикой прочитал свой секрет, а на чужой путь и на запись получил 403.

В KV версии 2 путь в политике содержит `data/`, а в команде `vault kv get secret/shop/api` его нет. Это самая частая причина
«права есть, а доступ запрещён».

```bash
vault kv put secret/shop/api stripe_key=new
vault kv get -version=1 -field=stripe_key secret/shop/api
```

Старые версии сохраняются. `put` заменяет весь набор полей, изменить одно — `patch`.

## Временный пароль к PostgreSQL

```bash
vault write database/roles/shop-app \
    db_name=shop \
    creation_statements="CREATE ROLE \"{{name}}\" LOGIN PASSWORD '{{password}}' VALID UNTIL '{{expiration}}' IN ROLE shop_owner;
                         ALTER ROLE \"{{name}}\" SET role = 'shop_owner';" \
    default_ttl=1h max_ttl=24h

vault read database/creds/shop-app
```

- `SET role` обязателен, если пользователь создаёт таблицы. Иначе владельцем станет временная роль, и удалить её Vault не
  сможет.
- Срок аренды истёк — роль исчезла. Новое подключение получило `role "v-approle-..." does not exist`.
- **Открытое соединение при этом продолжило работать.** Удаление роли не выгоняет: для срочного отзыва нужен ещё
  `pg_terminate_backend`.
- Аренду продлевают до `max_ttl`, потом берут новый пароль. Приложение должно уметь переподключиться с другим.

Этим занимается не Laravel, а Vault Agent рядом с ним: пишет файл с паролем и перезапускает процесс. Для PHP-FPM
подключение на каждый запрос упрощает дело, [воркеру](../../../languages/php/laravel/queues/index.md) нужен перезапуск.
С PgBouncer временные роли сочетаются плохо: у него свой список пользователей и отдельный пул на каждого.

## Шифрование без ключа

```bash
vault write transit/encrypt/pii plaintext="$(printf %s 87010000000 | base64)"
vault write -f transit/keys/pii/rotate
vault write transit/rewrap/pii ciphertext="vault:v1:..."
```

`rewrap` превратил `vault:v1:` в `vault:v2:`, не показав открытый текст. Подробнее —
[Key Management](../../../security/encryption/key-management/index.md).

## Журнал

```bash
vault audit enable file file_path=/vault/logs/audit.log
```

Значения в журнале заменены на HMAC, пути и имена видны. Если журнал включён, но записать в него нельзя, Vault **перестаёт
отвечать**. Полный диск журнала останавливает всё, поэтому журналов делают два.

## Проверка примеров

Vault 2.2.3 (хранение в памяти, без TLS, части ключа 3 и порог 2) и PostgreSQL 17: распечатывание, AppRole, политики, KV,
временные роли, transit, журнал. Kubernetes, auto-unseal, Agent, остановка при полном журнале и OpenBao — документация или
память.

## См. также

- [Ротация](../rotation/index.md), [Secret в Kubernetes](../../containerization/k8s/configuration/index.md).

## Источники

- [Vault: Seal/Unseal](https://developer.hashicorp.com/vault/docs/concepts/seal),
  [Lease](https://developer.hashicorp.com/vault/docs/concepts/lease),
  [Kubernetes auth](https://developer.hashicorp.com/vault/docs/auth/kubernetes),
  [PostgreSQL](https://developer.hashicorp.com/vault/docs/secrets/databases/postgresql)
