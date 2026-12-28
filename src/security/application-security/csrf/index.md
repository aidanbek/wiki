# CSRF (Cross-Site Request Forgery)

Чужой сайт заставляет браузер жертвы отправить запрос туда, где она авторизована. Работает потому, что cookie
браузер прикладывает сам.

Сверено с документацией и кодом `PreventRequestForgery` в Laravel 13.49; ветки проверены тестом (декабрь 2026).

## Когда угроза есть

| Аутентификация | CSRF |
|---|---|
| Cookie, в том числе с JWT внутри | Да |
| HTTP Basic, клиентский сертификат | Да, их браузер тоже прикладывает сам |
| `Authorization: Bearer`, который ставит JavaScript | Нет |
| [Подпись HMAC](../authentication/service-to-service/index.md), вебхуки | Нет |

Атака выглядит так:

```html
<form action="https://shop.example.kz/profile/phone" method="POST">
    <input type="hidden" name="phone" value="+77000000000">
</form>
<script>document.forms[0].submit()</script>
```

Ответ атакующий не прочитает, но телефон уже изменён. [CORS](../cors/index.md) не поможет: форма отправляется без
preflight.

## Защита

### Sec-Fetch-Site

Браузер сам сообщает, откуда запрос: `same-origin`, `same-site`, `cross-site` или `none`. Скрипт это значение
подменить не может. Заголовок приходит только по HTTPS.

### Токен

Непредсказуемое значение из сессии, которое форма или заголовок возвращает серверу. Чужой сайт его не знает.

### SameSite

`Lax` не отправляет cookie с межсайтовым `POST`, `Strict` — ни с каким межсайтовым запросом. Одного его мало: поддомены
считаются одним site, а `GET`, меняющий состояние, `Lax` пропустит.

## Laravel 13

Middleware называется `PreventRequestForgery` и работает в два шага: сначала `Sec-Fetch-Site`, затем токен. Прежние
`VerifyCsrfToken` и `ValidateCsrfToken` остались для совместимости.

| Запрос `POST` | Результат |
|---|---|
| `Sec-Fetch-Site: same-origin`, токена нет | Пропущен |
| `Sec-Fetch-Site: same-site`, токена нет | 419 |
| Заголовка нет, токена нет | 419 |
| `Sec-Fetch-Site: cross-site`, токен верный | Пропущен |

```php
->withMiddleware(function (Middleware $middleware): void {
    $middleware->preventRequestForgery(except: ['webhooks/*']);
})
```

- `originOnly: true` отключает токен целиком и отвечает 403. Клиенты без заголовка перестанут работать.
- `allowSameSite: true` доверяет всем поддоменам, включая забытые и сданные партнёрам.
- Токен берётся из `_token`, `X-CSRF-TOKEN` или `X-XSRF-TOKEN`. Последний axios заполняет сам из cookie
  `XSRF-TOKEN`.
- `GET`, `HEAD` и `OPTIONS` не проверяются, поэтому состояние они менять не должны.
- **В тестах проверка отключена.** Зелёный тест не доказывает, что форма защищена.

## Типичные ошибки

- `GET /orders/5/cancel`.
- `except: ['api/*']`, а API принимает сессионную cookie.
- Токен в cookie сравнивают с токеном в форме без привязки к сессии: поддомен подставит свою пару.
- Вход без защиты: жертву вводят в аккаунт атакующего, и она сохраняет туда свои данные.

## См. также

- [Сессии и Sanctum](../authentication/sessions/index.md), [XSS](../xss/index.md) — при XSS защита от CSRF бессильна.

## Источники

- [Laravel: CSRF Protection](https://laravel.com/docs/13.x/csrf)
- [OWASP: CSRF Prevention Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Cross-Site_Request_Forgery_Prevention_Cheat_Sheet.html)
