# Key Management

Шифрование превращает защиту данных в защиту ключа. Ключ меньше и его проще охранять, но его утечка открывает всё, а
потеря — уничтожает всё.

Класс ниже проверен тестом на PHP 8.5 (декабрь 2026).

## Конвертное шифрование

- **DEK** (data encryption key) шифрует данные. Свой на запись или файл.
- **KEK** (key encryption key) шифрует DEK. Хранится в KMS или Vault и в идеале не покидает его.

```text
данные ──DEK──► шифротекст          ┐ хранятся
DEK ────KEK───► завёрнутый DEK      ┘ рядом
```

```php
final class EnvelopeEncrypter
{
    private const CIPHER = 'aes-256-gcm';

    /**
     * @param array<string, string> $masterKeys
     */
    public function __construct(private readonly array $masterKeys, private readonly string $currentKeyId) {}

    /**
     * @return array{key_id: string, wrapped_key: string, data: string}
     */
    public function encrypt(string $plaintext, string $context): array
    {
        $dataKey = random_bytes(32);

        return [
            'key_id' => $this->currentKeyId,
            'wrapped_key' => $this->seal($dataKey, $this->masterKeys[$this->currentKeyId], $context),
            'data' => $this->seal($plaintext, $dataKey, $context),
        ];
    }

    /**
     * @param array{key_id: string, wrapped_key: string, data: string} $envelope
     */
    public function decrypt(array $envelope, string $context): string
    {
        $dataKey = $this->open($envelope['wrapped_key'], $this->masterKeys[$envelope['key_id']], $context);

        return $this->open($envelope['data'], $dataKey, $context);
    }

    /**
     * @param array{key_id: string, wrapped_key: string, data: string} $envelope
     * @return array{key_id: string, wrapped_key: string, data: string}
     */
    public function rewrap(array $envelope, string $context): array
    {
        $dataKey = $this->open($envelope['wrapped_key'], $this->masterKeys[$envelope['key_id']], $context);

        return [
            'key_id' => $this->currentKeyId,
            'wrapped_key' => $this->seal($dataKey, $this->masterKeys[$this->currentKeyId], $context),
            'data' => $envelope['data'],
        ];
    }

    private function seal(string $plaintext, string $key, string $context): string
    {
        $nonce = random_bytes(12);
        $ciphertext = openssl_encrypt($plaintext, self::CIPHER, $key, OPENSSL_RAW_DATA, $nonce, $tag, $context, 16);

        return base64_encode($nonce.$tag.$ciphertext);
    }

    private function open(string $sealed, string $key, string $context): string
    {
        $raw = base64_decode($sealed, true);

        if ($raw === false || strlen($raw) < 28) {
            throw new RuntimeException('Malformed ciphertext');
        }

        $plaintext = openssl_decrypt(
            substr($raw, 28),
            self::CIPHER,
            $key,
            OPENSSL_RAW_DATA,
            substr($raw, 0, 12),
            substr($raw, 12, 16),
            $context,
        );

        if ($plaintext === false) {
            throw new RuntimeException('Decryption failed');
        }

        return $plaintext;
    }
}
```

`$context` — например, `users:1`: с другим контекстом расшифровка не проходит. Здесь KEK лежит в памяти приложения; с
KMS вместо `seal` и `open` для ключа вызывают его API.

## Ротация KEK и перешифрование данных

Это разные операции:

| | Ротация KEK | Перешифрование данных |
|---|---|---|
| Что меняется | Только завёрнутые DEK (`rewrap`) | Сами данные |
| Объём | Десятки байт на запись | Всё |
| Когда | По расписанию | DEK утёк, сменился алгоритм |
| Помогает, если утёк KEK | Нет, если атакующий скопировал и завёрнутые DEK | Да |

В тесте после `rewrap` поле `data` не изменилось, а старый KEK стал не нужен.

Включённая «автоматическая ротация» в KMS обычно создаёт новую версию для новых операций. Старая версия остаётся для
расшифровки, а данные никто не трогал.

## Периоды

| Ключ | Ориентир |
|---|---|
| KEK | Раз в год |
| DEK | На запись; или до предела [nonce](../../cryptography/index.md#nonce) |
| Ключ подписи [JWT](../../application-security/jwt/index.md) | Раз в несколько месяцев |
| Ключ сертификата | При каждом выпуске |
| Любой | Немедленно при подозрении или уходе человека, который его видел |

Важнее срока — отработанная процедура. Ротация, которую ни разу не делали, в аварии не сработает.

## Где хранить

| Место | Что даёт | Чего не даёт |
|---|---|---|
| Переменная окружения | Не в коде | Видна в процессе, дампах, `phpinfo()` |
| Kubernetes Secret | Отдельные права | Base64 — не шифрование; нужно шифрование etcd |
| Vault Transit, облачный KMS | Ключ не выходит наружу, есть аудит | Сетевой вызов и новая зависимость |
| HSM | Ключ нельзя извлечь физически | Дорого |

Vault Transit работает как сервис: приложение отправляет данные или DEK, получает `vault:v1:…`. Версия ключа — в самом
шифротексте, `rewrap` переводит на новую, не раскрывая содержимое.

## Жизненный цикл

1. **Создание** — CSPRNG, сразу в хранилище. Не через чат и почту.
2. **Использование** — у каждого ключа одно назначение и свой идентификатор рядом с шифротекстом.
3. **Ротация** — несколько действующих версий: новая для шифрования, старые для чтения.
4. **Отзыв** — отключение с возможностью вернуть.
5. **Уничтожение** — после проверки, что ничего им не зашифровано, включая бэкапы. Обычно с задержкой в дни.

Уничтожение ключа — ещё и способ удалить данные (crypto-shredding). Если у пользователя свой DEK, достаточно удалить
его, и записи в бэкапах станут нечитаемыми. Копии завёрнутого DEK в тех же бэкапах этому мешают, поэтому ключи хранят и
копируют отдельно, с коротким сроком.

## Восстановление

- Копия ключей существует отдельно от копии данных, и её
  [восстановление проверяют](../../../infrastructure/backup-recovery/restore-testing/index.md).
- Ключ доступа к хранилищу ключей не лежит в самом хранилище.
- Ни один человек не может в одиночку выгрузить или уничтожить главный ключ.

## См. также

- [Secrets management](../../../infrastructure/secrets-management/index.md).

## Источники

- [OWASP: Key Management Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Key_Management_Cheat_Sheet.html)
- [Vault: Transit](https://developer.hashicorp.com/vault/docs/secrets/transit)
