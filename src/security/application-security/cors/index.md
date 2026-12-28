# CORS (Cross-Origin Resource Sharing)

Браузерный механизм, управляющий кросс-доменными HTTP-запросами. По умолчанию same-origin policy запрещает JavaScript
читать ответы с другого origin (протокол+домен+порт); CORS-заголовки позволяют серверу явно разрешить такой доступ.

## Как работает

- Preflight (OPTIONS-запрос) для непростых запросов.
- Заголовки: `Access-Control-Allow-Origin`, `Access-Control-Allow-Methods`, `Access-Control-Allow-Credentials` (cookies).
- `Access-Control-Allow-Origin` принимает один origin или `*`, список не допускается. Список разрешённых origin ведут на
  сервере, в ответ подставляют совпавший и добавляют `Vary: Origin`, иначе кэш отдаст ответ с чужим origin.

## Безопасность

- `*` вместе с credentials запрещён спецификацией: браузер отвергнет такой ответ.
- Реальная уязвимость — отражать в ответе любой присланный `Origin` или доверять `null` при
  `Access-Control-Allow-Credentials: true`: чужой сайт сможет читать ответы API от имени залогиненного пользователя.
- CORS не защищает от XSS и CSRF: он ограничивает только чтение ответа скриптом с другого origin.
