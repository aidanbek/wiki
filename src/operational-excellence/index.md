# Operational Excellence

Практики, которые держат систему живой в продакшене: как управляемо вносить изменения, реагировать на инциденты и
держать под контролем надёжность. Дополняет инженерные разделы — здесь про процессы вокруг эксплуатации.

## Разделы

- [Change Management](change-management/index.md) — контроль по уровню риска, план отката, freeze.
- [Incident Management](incident-management/index.md) — уровни, роли, статусы; дежурство, runbook'и, разборы.
- [SRE Practices](sre-practices/index.md) — SLI/SLO/error budget, toil, надёжность как продукт; расчёт
  бюджета ошибок и burn-rate алерты — в [SLO и error budget](sre-practices/slo/index.md).
- [DORA-метрики](dora-metrics/index.md) — пять метрик скорости и нестабильности поставки, как их измерять и
  как не надо применять.

## Зачем это знать

- Бо́льшую часть жизни система проводит в эксплуатации, а не в разработке — операционные практики определяют её
  надёжность.
- Хороший процесс инцидентов и blameless post-mortem превращают сбои в обучение, а не в поиск виноватых.
- Связано с [engineering-practices](../engineering-practices/index.md): там RFC, code review и документация.

## См. также

- [ADR](../engineering-practices/architecture-decisions/index.md) и
  [Tech Debt](../engineering-practices/tech-debt/index.md) — фиксация решений и управление техдолгом, страницы в
  engineering-practices.
- [Value Stream Mapping](../engineering-practices/value-stream-mapping/index.md) — поиск узких мест потока
  «идея → прод», объясняет значения DORA-метрик.
