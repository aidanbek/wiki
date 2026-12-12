# XSS (Cross-Site Scripting)

Внедрение вредоносных скриптов в доверенный сайт. Скрипт выполняется в браузере жертвы от имени сайта — отсюда кража
сессий, учётных данных, дефейс.

## Типы

- Stored — скрипт сохранён в БД и отдаётся всем.
- Reflected — приходит через параметры URL.
- DOM-based — внедрение на стороне клиентского JS.

## Защита

- Output encoding (HTML entities) — главный приём.
- Content Security Policy — второй слой: ограничивает, какие скрипты браузер исполнит, если внедрение всё же
  случилось; директивы и strict CSP — в [Security Headers](../../security-headers/index.md).
- Input validation и sanitization-библиотеки (DOMPurify); template engines с авто-экранированием.
- Никогда не вставлять недоверенные данные в JavaScript-контексты, HTML-атрибуты, CSS.

## См. также

- [OWASP Top 10](../../owasp-top-10/index.md) — XSS входит в категорию Injection.
