# mTLS (Mutual TLS)

Взаимный TLS: по сертификатам аутентифицируются обе стороны, а не только сервер как в обычном TLS. Клиент тоже
доказывает, кто он, — поэтому подходит для доверия между сервисами.

## Когда использовать

- Service-to-service auth в микросервисах.
- API authentication, zero trust архитектуры.
- Альтернатива API keys/токенам для внутренних сервисов.

## Плюсы

- Сильная двусторонняя аутентификация: identity сервиса подтверждена сертификатом, а не общим секретом.
- Шифрование канала и защита от MITM — те же, что у обычного TLS.

## Сложности

- Управление сертификатами: выпуск и rotation на каждый сервис.
- Service mesh (Istio, Linkerd) автоматизирует mTLS, снимая эту боль.

## См. также

- [TLS/SSL](../certificates/tls-ssl/index.md) — обычный TLS: handshake и конфигурация.
- [Encryption in Transit](../encryption/in-transit/index.md) — TLS среди других способов шифрования канала.
- [Certificate Management](../certificates/certificate-management/index.md) — выпуск и ротация сертификатов.
- [gRPC Best Practices](../../web-development/grpc/best-practices/index.md) — mTLS между gRPC-сервисами.
- [Webhook Security](../../web-development/webhooks/security/index.md) — mTLS как усиление подписи webhook.
