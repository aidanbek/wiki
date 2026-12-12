# Alerting

Уведомления при выходе показателей за пороги. Превращает пассивный мониторинг в активную реакцию: система сама зовёт
человека, когда что-то ломается. Главная опасность — alert fatigue: поток ложных срабатываний, на который перестают
реагировать.

## Как устроено

- Алерт срабатывает при нарушении порога (error rate, latency, насыщение ресурса).
- Уровни серьёзности: critical (звонок/пейдж, будит ночью) против warning (тикет, разберут днём).
- Escalation policies и on-call ротации определяют, кого и когда дёргать.
- Runbook'и описывают, что делать при конкретном алерте.

## Хорошие алерты

- Actionable: алерт должен требовать действия, иначе это шум — удаляй или понижай.
- Симптом-ориентированы: алертить лучше на то, что чувствует пользователь (рост ошибок/latency), а не на каждую метрику.
- Заглушаются на время плановых работ (maintenance windows), чтобы не плодить ложные пейджи.

## Разделы

- [Правила алертов и Alertmanager](alertmanager/index.md) — правила в Prometheus (`for`, labels, annotations),
  маршрутизация, группировка, inhibition, silences, симптомы против причин.

## См. также

- [SRE Practices](../../../operational-excellence/sre-practices/index.md) — SLO и error budget как источник порогов.
- [Grafana](../grafana/index.md) — Grafana Alerting в сравнении с Alertmanager.
- [On-Call](../../../operational-excellence/incident-management/on-call/index.md) и
  [Runbooks](../../../operational-excellence/incident-management/runbooks/index.md) — кто получает алерт и что с ним
  делает.
