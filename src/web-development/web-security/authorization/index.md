# Authorization

Определение того, что может делать уже аутентифицированный пользователь. Происходит после
[аутентификации](../authentication/index.md).

## Модели

- [RBAC](../../../security/access-control/rbac/index.md) (по ролям),
  [ABAC](../../../security/access-control/abac/index.md) (по атрибутам), ACL (списки доступа).
- Централизованный сервис авторизации или логика внутри приложения.

## Что проверяют

- Владение ресурсом, выданные права, оценка политик.

## Принципы

- Предотвращать privilege escalation: horizontal (доступ к данным другого пользователя) и vertical (доступ к
  admin-функциям).
- Каждый endpoint требует проверки авторизации, не только аутентификации.
- Fail closed — по умолчанию запрещать.

## См. также

- [Access Control](../../../security/access-control/index.md) — модели и принципы доступа подробнее.
- [OWASP Top 10](../../../security/owasp-top-10/index.md) — Broken Access Control как категория A01.
