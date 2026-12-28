# TLS

Протокол, который шифрует канал и подтверждает, что сервер — тот самый. SSL — устаревшее имя: все версии SSL, а также
TLS 1.0 и 1.1 отключены в современных системах.

Проверено на nginx 1.29 и OpenSSL 3.6; рекомендации — Mozilla Server Side TLS 6.0 (декабрь 2026).

## Рукопожатие TLS 1.3

```text
Клиент ─► ClientHello:  версии, шифры, ключ обмена, SNI, ALPN
Сервер ─► ServerHello:  выбранный шифр, ключ обмена
          {сертификат, подпись, Finished}     ← уже зашифровано
Клиент ─► {Finished} + первый запрос
```

Один round trip вместо двух в TLS 1.2.

- **SNI** — имя хоста в первом сообщении. По нему сервер выбирает сертификат, если на одном IP их много. Идёт открыто,
  пока не включён ECH.
- **ALPN** — выбор протокола (`h2`, `http/1.1`) в том же рукопожатии.
- **Прямая секретность** — ключи одноразовые, поэтому украденный позже ключ сертификата не расшифрует записанный
  трафик. В TLS 1.3 обязательна.
- **0-RTT** — данные в первом же пакете. Их можно повторить, поэтому только для безопасных запросов, а лучше выключить.

## Настройка

Mozilla оставила два профиля:

| Профиль | Версии | Когда |
|---|---|---|
| Modern | 1.3 | Свои клиенты, внутренние сервисы |
| Intermediate | 1.2 и 1.3 | Публичный сайт |

```nginx
ssl_protocols TLSv1.2 TLSv1.3;
ssl_ciphers ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305;
ssl_prefer_server_ciphers off;
```

- AES-128-GCM в списке первым — не ошибка: 128 бит достаточно.
- `ssl_ciphers` действует только на TLS 1.2; шифры 1.3 безопасны все.
- [HSTS](../../security-headers/index.md) не даёт браузеру перейти на HTTP. Начинают с малого `max-age`: отменить его у
  тех, кто уже получил заголовок, нельзя.

## Диагностика

```bash
openssl s_client -connect shop.example.kz:443 -servername shop.example.kz </dev/null
```

Из вывода опыта:

```text
Negotiated TLS1.3 group: X25519MLKEM768
Verification: OK
New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384
```

Первая строка — гибридный [постквантовый](../../cryptography/index.md) обмен, выбран по умолчанию. Попытка подключиться
по TLS 1.1 закончилась ошибкой `no protocols available`.

| Симптом | Причина |
|---|---|
| Браузер открывает, `curl` или PHP — нет | Сервер не отдаёт промежуточный сертификат |
| Приходит чужой сертификат | Нет `-servername` или правила для SNI |
| `certificate has expired`, а сертификат новый | Процесс не перечитал файл |
| Работает снаружи, но не из кластера | Внутренний CA не добавлен в образ |

Полная проверка — `testssl.sh` или SSL Labs.

## Где завершается TLS

Обычная цепочка — WAF, затем Traefik, затем сервис. На каждом завершении прокси передаёт исходную схему в
`X-Forwarded-Proto`. Приложение доверяет заголовку только от своих прокси (`trustProxies` в Laravel). Без этого ссылки
строятся на `http://`, а [cookie с `Secure`](../../application-security/authentication/sessions/index.md) ведут себя
непредсказуемо.

## См. также

- [Certificate Management](../certificate-management/index.md), [mTLS](../../mtls/index.md),
  [Traefik](../../../infrastructure/web-servers/traefik/index.md).

## Источники

- [RFC 8446: TLS 1.3](https://www.rfc-editor.org/rfc/rfc8446.html)
- [Mozilla SSL Configuration Generator](https://ssl-config.mozilla.org/)
