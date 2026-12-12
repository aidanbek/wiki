# OAuth

Фреймворк авторизации для делегированного доступа. Позволяет дать стороннему приложению ограниченный доступ к данным
пользователя без передачи ему пароля.

## Роли

- Resource owner (пользователь), client (приложение), authorization server, resource server.

## Flows

- Authorization code + PKCE — основной flow для всех клиентов; PKCE — расширение authorization code, а не отдельный
  flow. По RFC 9700 (BCP, январь 2025) PKCE обязателен для публичных клиентов (мобильные/SPA) и рекомендован для
  конфиденциальных (серверные приложения).
- Client credentials — service-to-service.
- Implicit — устарел; Resource Owner Password Credentials по RFC 9700 использовать нельзя.
- OAuth 2.1 закрепляет эти правила, но на декабрь 2026 остаётся черновиком IETF.

## Токены и расширения

- Access tokens (короткоживущие) + refresh tokens (долгоживущие).
- Scopes задают гранулярность прав.
- OAuth 2.0 — про авторизацию; OpenID Connect добавляет слой аутентификации.
