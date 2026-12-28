# OAuth и OpenID Connect

OAuth 2.0 — делегированный доступ: приложение получает ограниченное право действовать от имени пользователя, не зная
его пароля. OpenID Connect (OIDC) добавляет к нему ответ на вопрос «кто вошёл».

Сверено с RFC 9700, RFC 9449, RFC 7009, RFC 7662 и OpenID Connect Core 1.0; ротация refresh-токена проверена тестом
на Laravel 13.49 (декабрь 2026).

## Роли

- Resource owner — пользователь.
- Client — приложение. Конфиденциальный клиент хранит секрет (сервер), публичный не может (SPA, мобильное).
- Authorization server — выдаёт токены.
- Resource server — API, который их принимает.

## Flows

| Flow | Когда |
|---|---|
| Authorization code + PKCE | Любой вход с участием пользователя |
| Client credentials | Сервис от своего имени |
| Device authorization | Телевизор, CLI |
| Implicit, password grant | Не использовать (RFC 9700) |

По RFC 9700 PKCE обязателен для публичных клиентов и рекомендован для конфиденциальных. OAuth 2.1 закрепляет эти
правила, но на декабрь 2026 остаётся черновиком.

## Authorization code + PKCE

```text
1. Клиент:  code_verifier = random; code_challenge = BASE64URL(SHA256(code_verifier))
2. Браузер: GET /authorize?response_type=code&client_id=…&redirect_uri=…&scope=openid profile
            &state=…&nonce=…&code_challenge=…&code_challenge_method=S256
3. Сервер:  302 redirect_uri?code=…&state=…
4. Клиент:  POST /token  grant_type=authorization_code, code, redirect_uri, code_verifier
5. Сервер:  access_token, refresh_token, id_token
```

| Параметр | От чего защищает | Кто проверяет |
|---|---|---|
| `state` | CSRF на адрес возврата: жертву вводят в чужой аккаунт | Клиент, по своей сессии |
| `code_challenge` | Перехваченный код бесполезен без `code_verifier` | Сервер авторизации |
| `nonce` | Подстановка чужого или старого ID token | Клиент, по claim в токене |
| `redirect_uri` | Отправка кода на адрес атакующего | Сервер, точным сравнением строк |

## OpenID Connect

### ID token и access token

| | ID token | Access token |
|---|---|---|
| Отвечает на | Кто вошёл и когда | Что разрешено |
| Кому адресован | Клиенту (`aud` = `client_id`) | API |
| Формат | Всегда JWT | Любой, часто непрозрачный |
| Куда отправлять | Никуда | В `Authorization` к API |

Две частые ошибки — слать ID token в API и считать access token доказательством входа. Во втором случае токен,
выданный другому приложению, откроет аккаунт пользователя у вас.

### Проверка ID token

1. `iss` точно совпадает с ожидаемым издателем.
2. `aud` содержит ваш `client_id`, и нет лишних получателей.
3. Подпись — ключом из JWKS издателя, алгоритм из ожидаемого списка.
4. `exp` не прошёл, `iat` не слишком старый.
5. `nonce` равен отправленному.

Пользователя связывают по паре `iss` + `sub`. Email для этого не годится: он меняется и бывает неподтверждённым
(`email_verified`). Автоматическая привязка к существующему аккаунту по email у провайдера, который его не проверяет,
— захват аккаунта.

### Discovery и JWKS

Адреса и ключи берут из `/.well-known/openid-configuration` и `jwks_uri`. Ответы кэшируют. При незнакомом `kid` JWKS
перечитывают, но с ограничением частоты: иначе поток токенов со случайным `kid` превращается в нагрузку на
провайдера.

### Выход

Локальный выход завершает сессию у вас, но не у провайдера: следующий вход пройдёт без пароля. Для полного выхода —
`end_session_endpoint` (RP-Initiated Logout). Обратное уведомление от провайдера — Back-Channel Logout.

## Refresh-токены

Access token короткий (минуты), refresh token продлевает доступ. Украденный refresh token опаснее, поэтому для
публичных клиентов RFC 9700 требует либо привязку к клиенту, либо ротацию.

**Ротация:** каждое обновление выдаёт новый refresh token, старый гаснет. Если погашенный предъявлен снова, копий
было две. Сервер не знает, кто из двоих вор, и отзывает всю цепочку.

```php
final class RefreshTokenRotator
{
    public function issue(int $userId, ?string $familyId = null): string
    {
        $token = Str::random(64);

        DB::table('refresh_tokens')->insert([
            'user_id' => $userId,
            'family_id' => $familyId ?? (string) Str::uuid(),
            'token_hash' => hash('sha256', $token),
            'expires_at' => now()->addDays(30),
        ]);

        return $token;
    }

    public function rotate(string $token): ?string
    {
        return DB::transaction(function () use ($token): ?string {
            $row = DB::table('refresh_tokens')
                ->where('token_hash', hash('sha256', $token))
                ->first();

            if ($row === null || $row->revoked_at !== null || now()->gte($row->expires_at)) {
                return null;
            }

            $used = DB::table('refresh_tokens')
                ->where('id', $row->id)
                ->whereNull('used_at')
                ->whereNull('revoked_at')
                ->update(['used_at' => now()]);

            if ($used === 0) {
                DB::table('refresh_tokens')
                    ->where('family_id', $row->family_id)
                    ->whereNull('revoked_at')
                    ->update(['revoked_at' => now()]);

                return null;
            }

            return $this->issue($row->user_id, $row->family_id);
        });
    }
}
```

- Гашение — `UPDATE … WHERE used_at IS NULL`: из параллельных запросов пройдёт один.
- Отзывается семейство, а не все токены пользователя: другие устройства продолжают работать.
- Честный клиент тоже способен предъявить токен дважды: две вкладки или потерянный ответ. На клиенте обновление
  делают под блокировкой. Иногда на сервере дают окно в несколько секунд — ценой того же окна для вора.
- Повторное предъявление — событие безопасности: его пишут в лог и считают.

**Привязка (DPoP, RFC 9449):** клиент держит ключевую пару и подписывает каждый запрос, токен содержит отпечаток
ключа. Без закрытого ключа токен бесполезен. Другой способ — сертификат mTLS (RFC 8705).

## Проверка и отзыв

- **Introspection (RFC 7662)** — API спрашивает сервер авторизации, действителен ли токен. Отзыв виден сразу, цена —
  сетевой вызов. Кэш ответа на N секунд откладывает отзыв на те же N секунд.
- **Revocation (RFC 7009)** — клиент сообщает, что токен больше не нужен, например при выходе.
- [JWT](../jwt/index.md) проверяется локально, отзыв — только сроком или списком.

## Scope — не права пользователя

Scope ограничивает приложение: «может читать заказы». Чьи именно заказы, решает
[авторизация](../authorization/index.md) в API. Итоговое право — пересечение scope и прав пользователя.

## Laravel

- Вход через внешнего провайдера — Socialite. `stateless()` отключает проверку `state`, без нужды его не вызывают.
- Свой сервер авторизации для сторонних клиентов — Passport.
- Для своего SPA и мобильного приложения OAuth обычно не нужен, хватает
  [Sanctum](../authentication/sessions/index.md).

## См. также

- [Authentication](../authentication/index.md), [Между сервисами](../authentication/service-to-service/index.md).

## Источники

- [RFC 9700: Best Current Practice for OAuth 2.0 Security](https://www.rfc-editor.org/rfc/rfc9700.html)
- [OpenID Connect Core 1.0](https://openid.net/specs/openid-connect-core-1_0.html)
- [RFC 9449: DPoP](https://www.rfc-editor.org/rfc/rfc9449.html)
- [RFC 7662: Token Introspection](https://www.rfc-editor.org/rfc/rfc7662.html),
  [RFC 7009: Token Revocation](https://www.rfc-editor.org/rfc/rfc7009.html)
