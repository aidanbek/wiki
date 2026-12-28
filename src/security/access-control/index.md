# Access Control

Кто и что может делать в системе. Управление тем, какие субъекты (пользователи, сервисы) имеют доступ к каким ресурсам
и операциям — после того как личность подтверждена аутентификацией.

## Модели

- [RBAC](rbac/index.md) — доступ по ролям; роли назначаются пользователям.
- [Kubernetes RBAC](kubernetes-rbac/index.md) — роли в кластере, ServiceAccount, опасные права.
- [ABAC](abac/index.md) — доступ по атрибутам (пользователя, ресурса, окружения); более гибко и динамично.
- [ReBAC](rebac/index.md) — доступ по связям между объектами (Zanzibar, OpenFGA).
- ACL — список доступа на самом ресурсе: кому и какие операции разрешены.

## Принципы

- [Least Privilege](least-privilege/index.md) — выдавать минимум прав, необходимых для задачи.
- [Row-Level Security](row-level-security/index.md) — изоляция строк на уровне PostgreSQL.
- [Роли и права в PostgreSQL](../../databases/relational/postgres/roles-and-privileges/index.md) — владелец, миграции,
  приложение и чтение под разными ролями.
- Default deny — по умолчанию запрещено, доступ выдаётся явно.
- Separation of duties — ни один человек не контролирует процесс end-to-end.
- Регулярные access reviews и [журнал действий](../security-logging/index.md) — кто, к чему и когда обращался.

## См. также

- [Authorization](../application-security/authorization/index.md) — проверка прав на уровне запроса и ресурса, IDOR.
