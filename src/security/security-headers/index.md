# Security Headers

HTTP-заголовки ответа, повышающие безопасность на стороне браузера. Дешёвые wins: большинство добавляются на уровне
reverse proxy/CDN, без правок приложения; исключение — CSP с nonce/hash, ему нужно участие приложения.

## Ключевые заголовки

- `Strict-Transport-Security` (HSTS) — принудительный HTTPS; параметры `max-age`, `includeSubDomains`, `preload`.
- `Content-Security-Policy` (CSP) — защита от XSS; strict CSP на nonce/hash + `strict-dynamic` надёжнее allowlist
  доменов (он считается обходимым). Trusted Types дополняют strict CSP.
- `X-Frame-Options` — защита от clickjacking; заменён директивой CSP `frame-ancestors`, оставляют для старых
  браузеров.
- `X-XSS-Protection` — не выставлять или явно отключать.
- `X-Content-Type-Options` — запрет MIME sniffing.
- `Referrer-Policy` — контроль передачи referrer.

## Практика

- Проверка конфигурации: securityheaders.com.
- CSP — самый сложный заголовок; начинать в report-only режиме, чтобы не сломать сайт.

## См. также

- [XSS](../application-security/xss/index.md) — атака, от которой защищает CSP.
