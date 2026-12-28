# SSRF (Server-Side Request Forgery)

Сервер делает запрос по адресу, который выбрал атакующий. Опасность в том, что запрос идёт изнутри периметра:
внутренние сервисы, админки, метаданные облака.

Результаты `filter_var` и класс проверки получены запуском на PHP 8.5 (декабрь 2026).

## Где возникает

- Импорт прайса или картинки по ссылке, превью, [вебхуки](../../../web-development/webhooks/security/index.md).
- Генерация PDF из HTML: браузер на сервере загрузит `<img src="http://10.0.0.5/">`.
- Адрес, собранный из параметра: `"https://api.example.kz/{$path}"`. Значение `@evil.kz` или `../admin` меняет цель.

Ответ видеть необязательно: по коду, времени и тексту ошибки узнают, какие порты открыты (blind SSRF).

## Цели

| Адрес | Что там |
|---|---|
| `169.254.169.254` | Метаданные AWS, GCP, Azure, OpenStack: временные ключи |
| `127.0.0.1`, `::1` | Сервисы, доступные только локально |
| `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `fc00::/7` | Внутренняя сеть, поды и сервисы Kubernetes |
| `kubernetes.default.svc` | API Kubernetes |
| Elasticsearch, Redis без пароля | Данные напрямую |

## Защита

### Список разрешённых

Если адресов конечное число (банк, служба доставки), разрешают только их. Всё ниже — для случая, когда адрес
действительно произвольный.

### Проверка адреса

Флаги `filter_var` пропускают больше, чем кажется:

| Адрес | `NO_PRIV_RANGE \| NO_RES_RANGE` | `GLOBAL_RANGE` |
|---|---|---|
| `10.0.0.1`, `127.0.0.1`, `169.254.169.254`, `0.0.0.0` | отклонён | отклонён |
| `::1`, `fc00::1`, `fe80::1`, `::ffff:10.0.0.1` | отклонён | отклонён |
| `100.64.0.1` (CGNAT) | **пропущен** | отклонён |
| `192.0.2.1`, `198.18.0.1` | **пропущен** | отклонён |
| `224.0.0.1` (multicast) | **пропущен** | **пропущен** |
| `64:ff9b::a00:1` (NAT64 для `10.0.0.1`) | **пропущен** | **пропущен** |

`FILTER_FLAG_GLOBAL_RANGE` (PHP 8.2+) строже, но и его дополняют списком:

```php
final class OutboundUrlGuard
{
    private const EXTRA_BLOCKED = ['224.0.0.0/4', 'ff00::/8', '64:ff9b::/96', '64:ff9b:1::/48', '2002::/16'];

    /**
     * @param Closure(string): list<string> $resolve
     * @param list<string> $ownNetworks
     */
    public function __construct(private readonly Closure $resolve, private readonly array $ownNetworks = []) {}

    /**
     * @return array{host: string, ip: string}
     */
    public function check(string $url): array
    {
        $parts = parse_url($url);
        $host = trim($parts['host'] ?? '', '[]');

        if (($parts['scheme'] ?? '') !== 'https' || $host === '' || isset($parts['user']) || ($parts['port'] ?? 443) !== 443) {
            throw new InvalidArgumentException('URL is not allowed');
        }

        $ips = filter_var($host, FILTER_VALIDATE_IP) !== false ? [$host] : ($this->resolve)($host);

        if ($ips === []) {
            throw new InvalidArgumentException('Host does not resolve');
        }

        foreach ($ips as $ip) {
            if (! $this->isPublic($ip)) {
                throw new InvalidArgumentException('Address is not allowed');
            }
        }

        return ['host' => $host, 'ip' => $ips[0]];
    }

    private function isPublic(string $ip): bool
    {
        return filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_GLOBAL_RANGE) !== false
            && ! IpUtils::checkIp($ip, [...self::EXTRA_BLOCKED, ...$this->ownNetworks]);
    }
}
```

- Отклоняется весь хост, если хотя бы один из его адресов внутренний.
- В `$ownNetworks` передают свои публичные сети: снаружи они обычные, а изнутри могут быть доверенными.
- `2130706433` и `127.1` — это `127.0.0.1` в другой записи: `filter_var` их адресом не считает, а системный резолвер
  понимает. Поэтому проверяют результат разрешения имени, а не строку.

### Соединение с проверенным адресом

Между проверкой и запросом DNS может ответить иначе (DNS rebinding). Имя разрешают один раз и соединяются с тем же IP:

```php
$target = $guard->check($url);
$ip = str_contains($target['ip'], ':') ? "[{$target['ip']}]" : $target['ip'];

$response = Http::timeout(10)
    ->connectTimeout(3)
    ->withoutRedirecting()
    ->withOptions(['curl' => [CURLOPT_RESOLVE => ["{$target['host']}:443:{$ip}"]]])
    ->get($url);
```

Редиректы выключены: `302` на внутренний адрес обошёл бы проверку. Если они нужны, каждый новый адрес проходит
`check()` заново.

### Сеть

Код проверки однажды обойдут. Второй слой не зависит от него:

- NetworkPolicy: воркеру, который ходит по чужим ссылкам, закрыты внутренние сети и адрес метаданных;
- исходящий прокси, который сам проверяет адреса;
- IMDSv2 в AWS: токен запрашивается методом `PUT`, простым `GET` ключи не получить;
- внутренние сервисы требуют [аутентификацию](../authentication/service-to-service/index.md).

### Ответ

Клиенту не возвращают тело и текст ошибки соединения. Размер и время ответа ограничивают.

## См. также

- [Загрузка файлов](../file-uploads/index.md).
- [OWASP API7:2023](../../owasp-top-10/api-security/index.md).

## Источники

- [OWASP: SSRF Prevention Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Server_Side_Request_Forgery_Prevention_Cheat_Sheet.html)
- [PHP: константы filter](https://www.php.net/manual/en/filter.constants.php)
- [IANA: IPv4 Special-Purpose Address Registry](https://www.iana.org/assignments/iana-ipv4-special-registry/iana-ipv4-special-registry.xhtml)
