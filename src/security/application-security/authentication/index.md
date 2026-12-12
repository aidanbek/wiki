# Authentication

Проверка того, кто пользователь. Не путать с [авторизацией](../authorization/index.md): аутентификация отвечает на
«кто ты», авторизация — «что тебе можно».

## Методы

- Username/password — слабейший сам по себе.
- MFA — что-то, что знаешь + что имеешь/чем являешься.
- SSO (Single Sign-On), passwordless (magic links, WebAuthn).

## Сессии vs токены

- Session-based — сервер хранит сессию, в cookie лежит session ID.
- Token-based — JWT/OAuth токены, сервер stateless.

## Защита

- Хранение паролей: Argon2id по умолчанию, bcrypt — только для legacy; алгоритмы, соль и параметры —
  в [password hashing](../../password-hashing/index.md).
- От brute force и credential stuffing: throttling и растущие задержки после неудачных попыток, проверка паролей
  по базам утечек. Жёсткий account lockout сам даёт DoS по чужим аккаунтам; CAPTCHA — только дополнительный слой.
- Password reset через email-токен (ограниченный по времени, одноразовый).

## См. также

- [OWASP Top 10](../../owasp-top-10/index.md) — Authentication Failures как категория A07.
