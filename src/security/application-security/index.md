# Application Security

Прикладная безопасность веб-приложений: подтвердить, кто пользователь (authentication), решить, что ему можно
(authorization), и закрыть типовые векторы атак на стороне браузера и сервера.

## Идентичность и доступ

- [Authentication](authentication/index.md) — проверка, кто это: [сессии и Sanctum](authentication/sessions/index.md),
  [OTP](authentication/otp/index.md), [между сервисами](authentication/service-to-service/index.md).
- [Authorization](authorization/index.md) — что аутентифицированному можно.
- [OAuth и OpenID Connect](oauth/index.md), [JWT](jwt/index.md) — делегированный доступ и токены.

## Защита от атак

- [XSS](xss/index.md) — внедрение скриптов на доверенный сайт.
- [SQL Injection](sql-injection/index.md) — внедрение SQL через ввод.
- [CSRF](csrf/index.md) — подделка запроса от имени пользователя.
- [CORS](cors/index.md) — браузерные правила кросс-доменных запросов.
- [SSRF](ssrf/index.md) — подделка запросов со стороны сервера.
- [Загрузка файлов](file-uploads/index.md) — zip-бомбы, XXE, CSV injection.

## Сквозной принцип

- Fail closed — по умолчанию запрещать; проверять авторизацию на каждом endpoint, а не только аутентификацию.

## См. также

- [Security](../index.md) — общая безопасность: доступ, шифрование, инфраструктура, OWASP.
- [Access Control](../access-control/index.md) — модели доступа (RBAC, ABAC, ReBAC), RLS и least privilege.
- [OWASP API Security Top 10](../owasp-top-10/api-security/index.md) — риски API и вопросы для ревью.
- [Password Hashing](../password-hashing/index.md), [Security Headers](../security-headers/index.md) — хранение
  паролей и защитные заголовки, включая CSP.
