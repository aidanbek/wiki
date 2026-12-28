# Аутентификация между сервисами

Вызов без пользователя: воркер обращается к API, партнёр присылает прайс-лист. Внутренняя сеть — не доказательство
личности: один скомпрометированный под получает доступ ко всему, что ей доверяет.

Код проверен тестами на Laravel 13.49 (декабрь 2026).

## Выбор

| Схема | Что при перехвате запроса | Ротация | Когда |
|---|---|---|---|
| API-ключ | Ключ утёк, можно всё | Ручная | Внутренние вызовы по TLS, простые интеграции |
| Подпись HMAC | Утёк один запрос | Ручная, секрет у обеих сторон | Партнёры, запись, деньги |
| Client credentials | Утёк токен на минуты | Секрет клиента — ручная | Много сервисов, есть сервер авторизации |
| [mTLS](../../../mtls/index.md) | Перехватывать нечего | Автоматическая в mesh | Kubernetes с mesh, строгие требования |

По умолчанию — API-ключ с областью действия и сроком. Подпись берут, когда запрос проходит через чужие прокси или
попадает в логи.

## API-ключи

Ключ — это пароль машины. Отличие одно: он случайный и длинный, поэтому медленный хеш не нужен, хватает SHA-256.

```php
$key = 'cc_live_'.bin2hex(random_bytes(32));
```

- В базе — хеш, клиент, область действия, срок, время отзыва. Сам ключ показывают один раз.
- Один ключ — один потребитель и одна среда. Общий ключ нельзя отозвать, не сломав остальных, и по логам не видно,
  кто звонил.
- Префикс помогает [сканеру секретов](../../../secret-scanning/index.md) и поддержке.
- Ключ передают в заголовке, а не в query-строке: адреса попадают в логи.

```php
final class AuthenticateApiKey
{
    public function handle(Request $request, Closure $next, string $scope): Response
    {
        $key = DB::table('api_keys')
            ->where('key_hash', hash('sha256', (string) $request->header('Api-Key')))
            ->whereNull('revoked_at')
            ->where('expires_at', '>', now())
            ->first();

        abort_if($key === null, 401);
        abort_unless(in_array($scope, json_decode($key->scopes, true), true), 403);

        $request->attributes->set('service', $key->client);

        return $next($request);
    }
}
```

Поиск по хешу снимает вопрос о сравнении за постоянное время: время ответа зависит от хеша, а его атакующий не
контролирует посимвольно. Если ключ лежит в конфиге и сравнивается напрямую, нужен `hash_equals`:

```php
hash_equals(config('services.importer.key'), (string) $request->header('Api-Key'))
```

Пустое значение в конфиге при пустом заголовке даст совпадение. Отсутствие ключа должно ронять приложение на старте.

### Ротация

1. Выпустить второй ключ для того же клиента; действуют оба.
2. Перевести клиента на новый.
3. Убедиться по логам, что старый не используется (для этого пишут идентификатор ключа, не сам ключ).
4. Отозвать старый.

Схема, где у клиента возможен только один ключ, делает ротацию простоем — поэтому её не проводят никогда.

## Подпись запроса

Отправитель подписывает содержимое секретом, сам секрет по сети не идёт. В подпись входит всё, что меняет смысл
запроса:

```php
final class RequestSigner
{
    public function sign(
        string $secret,
        string $method,
        string $pathWithQuery,
        string $timestamp,
        string $nonce,
        string $body,
    ): string {
        $payload = implode("\n", [
            strtoupper($method),
            $pathWithQuery,
            $timestamp,
            $nonce,
            hash('sha256', $body),
        ]);

        return hash_hmac('sha256', $payload, $secret);
    }
}
```

Без метода и пути подпись от `GET /offers/1` подошла бы к `DELETE /offers/1`. Без query-строки меняются фильтры. Без
времени и nonce запрос можно повторить.

```php
final class VerifyServiceSignature
{
    private const TOLERANCE_SECONDS = 300;

    public function __construct(private readonly RequestSigner $signer) {}

    public function handle(Request $request, Closure $next): Response
    {
        $client = (string) $request->header('X-Client-Id');
        $timestamp = (string) $request->header('X-Timestamp');
        $nonce = (string) $request->header('X-Nonce');
        $signature = (string) $request->header('X-Signature');

        if (! ctype_digit($timestamp) || abs(time() - (int) $timestamp) > self::TOLERANCE_SECONDS) {
            abort(401);
        }

        if (preg_match('/^[A-Za-z0-9_-]{16,64}$/', $nonce) !== 1 || ! $this->matches($request, $client, $timestamp, $nonce, $signature)) {
            abort(401);
        }

        if (! Cache::add("nonce:{$client}:{$nonce}", 1, 2 * self::TOLERANCE_SECONDS)) {
            abort(401);
        }

        $request->attributes->set('service', $client);

        return $next($request);
    }

    private function matches(Request $request, string $client, string $timestamp, string $nonce, string $signature): bool
    {
        $valid = false;

        foreach (config('services.clients')[$client] ?? [] as $secret) {
            $expected = $this->signer->sign(
                $secret,
                $request->getMethod(),
                $request->getRequestUri(),
                $timestamp,
                $nonce,
                $request->getContent(),
            );

            $valid = hash_equals($expected, $signature) || $valid;
        }

        return $valid;
    }
}
```

- Секретов у клиента список — на время ротации.
- Nonce запоминают после проверки подписи, иначе мусорными запросами забивают хранилище. Срок — двойной допуск:
  метка может быть и из будущего.
- `Cache::add` атомарен в Redis. Хранилище должно быть общим для всех подов, драйвер `array` или `file` не подходит.
- `getRequestUri()` возвращает строку как пришла. Прокси, который переписывает путь или порядок параметров, сломает
  подпись — это проверяют на стенде с тем же ingress.
- Nonce защищает от повтора того же запроса. Клиент при сетевой ошибке повторяет с новым nonce, поэтому
  [идемпотентность](../../../../web-development/api-design/idempotency/index.md) нужна отдельно.

Для новых публичных API есть стандарт — HTTP Message Signatures (RFC 9421). Он описывает то же самое: перечень
подписанных компонентов, `created`, `nonce`, `keyid`. Для обратного направления схема разобрана в
[Webhook Security](../../../../web-development/webhooks/security/index.md).

## Личность пользователя в цепочке вызовов

Когда сервис вызывает другой по запросу пользователя, передают и то и другое: кто вызывает и от чьего имени.
Заголовку `X-User-Id` верят, только если аутентифицирован сервис, который его поставил, и ему это разрешено. Входной
прокси обязан удалять такой заголовок из внешних запросов.

## Типичные ошибки

- Один ключ на все сервисы и среды.
- Ключ без срока и области действия.
- Сравнение через `==`.
- Ключ в репозитории, в образе или в переменной фронтенда.
- «Внутренний» API без проверки, доступный через общий ingress.

## См. также

- [Secrets management](../../../../infrastructure/secrets-management/index.md) — где хранить ключи.
- [OAuth: client credentials](../../oauth/index.md).

## Источники

- [RFC 9421: HTTP Message Signatures](https://www.rfc-editor.org/rfc/rfc9421.html)
- [OWASP: Secrets Management Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Secrets_Management_Cheat_Sheet.html)
