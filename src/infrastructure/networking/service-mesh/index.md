# Service Mesh

Инфраструктурный слой для управления service-to-service коммуникацией в микросервисах через прокси: классически —
sidecar рядом с каждым сервисом, в Istio с версии 1.24 (ноябрь 2024, GA) — ещё и ambient mode без sidecar.

## Как работает

- Рядом с каждым сервисом — sidecar proxy (Envoy в Istio и Consul, linkerd2-proxy в Linkerd), перехватывающий весь
  сетевой трафик; в ambient mode Istio вместо него — общий L4-прокси ztunnel на узле и L7 waypoint-прокси вне подов
  приложения.
- Data plane (прокси) реализует cross-cutting concerns: load balancing, retries, circuit breaking, metrics, tracing,
  mTLS.
- Control plane (Istio, Linkerd, Consul) управляет конфигурацией всех прокси.

## Плюсы

- Приложение не знает о mesh — прозрачно получает resilience, observability и security без правок кода.

## Trade-offs

- Своя сложность: learning curve, накладные расходы на ресурсы и latency.
- Оправдан при большом числе сервисов (>10-20) и серьёзных требованиях к надёжности/безопасности (см. [microservices](../../../fundamentals/app-architecture/microservices/index.md),
  [infrastructure/resilience](../../resilience/index.md)).
