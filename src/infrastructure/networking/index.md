# Networking

Как трафик доходит до приложения и распределяется внутри системы. От разрешения имени в адрес (DNS) и транспортных
протоколов (TCP/IP) до распределения нагрузки (load balancers), фильтрации трафика (firewalls), прокси, VPN, NAT и
service mesh.

## Разделы

- [TCP-IP](tcp-ip/index.md) — ошибки подключения, состояния, очередь, порты, где тратится время.
- [DNS](dns/index.md) — записи, TTL, отрицательный кэш, `dig`.
- [Load-Balancers](load-balancers/index.md) — L4 и L7, алгоритмы с замером, проверки здоровья.
- [Firewalls](firewalls/index.md) — nftables, security groups, WAF.
- [Proxy](proxy/index.md) — forward и reverse прокси.
- [VPN](vpn/index.md) — зашифрованные туннели и удалённый доступ.
- [NAT](nat/index.md) — трансляция сетевых адресов.
- [Service-Mesh](service-mesh/index.md) — инфраструктурный слой service-to-service коммуникации через прокси.

## Зачем это знать

- Отладка задержек, потерь пакетов и «висящих» соединений требует понимания TCP/IP.
- DNS и балансировка — основа service discovery и горизонтального масштабирования.
- Firewalls и защита по слоям (defense in depth) — фундамент сетевой безопасности.

## См. также

- [web-development/http](../../web-development/http/index.md) — прикладной протокол: HTTP/2 и HTTP/3 (QUIC).
- [Путь запроса](../web-servers/request-path/index.md) — WAF, Traefik, nginx и PHP-FPM вместе.
- [TLS](../../security/certificates/tls-ssl/index.md) — рукопожатие, SNI, цепочки, где завершать.
