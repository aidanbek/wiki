# Engineering Practices

Практики совместной разработки, не привязанные к конкретной технологии: как ревьюить код, писать документацию, оценивать
задачи, принимать и фиксировать командные решения, управлять техдолгом. Влияют на скорость и качество команды не меньше,
чем выбор стека.

## Разделы

- [Code Review](code-review/index.md) — проверка изменений перед слиянием.
- [Documentation](documentation/index.md) — что и как документировать.
- [RFC Process](rfc/index.md) — обсуждение значимых решений до реализации.
- [Estimation](estimation/index.md) — оценка трудоёмкости задач.
- [Architecture Decision Records (ADR)](architecture-decisions/index.md) — фиксация значимых архитектурных решений и
  их контекста.
- [Tech Debt](tech-debt/index.md) — осознанное управление техническим долгом.
- [C4 Model](c4-model/index.md) — уровни архитектурных диаграмм, нотация, модель на Structurizr DSL.
- [Value Stream Mapping](value-stream-mapping/index.md) — карта потока «идея → прод»: lead time, process
  time, %C&A и выбор улучшения.
- [Technical Leadership](technical-leadership/index.md) — архетипы Staff-инженера, решения без формальной
  власти, strategy и vision, glue work.

## Зачем это знать

- Код пишется один раз, а читается и поддерживается многократно — практики оптимизируют именно это.
- Хорошие процессы распространяют знания по команде и снижают bus factor.
- Принятые решения фиксируют в [ADR](architecture-decisions/index.md), а контроль
  [техдолга](tech-debt/index.md) сохраняет скорость разработки на длинной дистанции.
- Связано с [operational-excellence](../operational-excellence/index.md) и
  [development-methodology](../fundamentals/development-methodology/index.md).
