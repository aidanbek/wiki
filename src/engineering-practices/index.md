# Engineering Practices

Практики совместной разработки, не привязанные к конкретной технологии: как ревьюить код, писать документацию, оценивать
задачи, принимать и фиксировать командные решения, управлять техдолгом. Влияют на скорость и качество команды не меньше,
чем выбор стека.

## Разделы

- [Code Review](code-review/index.md) — размер MR, срок ответа, префиксы комментариев, цепочки, чек-лист автора.
- [Documentation](documentation/index.md) — виды документов, docs-as-code, владение и ревизия.
- [RFC Process](rfc/index.md) — когда писать, жизненный цикл, кто решает, шаблон.
- [Дизайн-доки](design-docs/index.md) — структура, не-цели, ревью, one-pager.
- [Estimation](estimation/index.md) — прогноз по истории, три точки, похожие проекты, разговор о сроке.
- [Architecture Decision Records (ADR)](architecture-decisions/index.md) — фиксация значимых архитектурных решений и
  их контекста.
- [Tech Debt](tech-debt/index.md) — поиск горячих точек, запись долга, разговор с бизнесом.
- [C4 Model](c4-model/index.md) — уровни архитектурных диаграмм, нотация, модель на Structurizr DSL.
- [Value Stream Mapping](value-stream-mapping/index.md) — карта потока «идея → прод»: lead time, process
  time, %C&A и выбор улучшения.
- [Technical Leadership](technical-leadership/index.md) — архетипы Staff-инженера, решения без формальной
  власти, strategy и vision, glue work.

### Люди и планирование

- [Менторинг, делегирование и рост](mentoring/index.md) — уровни передачи, обратная связь, план роста.
- [Онбординг](onboarding/index.md) — вехи, первая неделя, лестница задач.
- [Technical Interview](technical-interview/index.md) — критерии, план, шкала, решение.
- [Приоритизация](prioritization/index.md) — RICE, стоимость задержки, техническая работа в плане.
- [Декомпозиция](task-decomposition/index.md) — вертикальные части, приёмы, описание задачи.
- [Продуктивность: SPACE и DevEx](developer-productivity/index.md) — какие метрики брать и чего не мерить.
- [Зависимости между командами](cross-team-dependencies/index.md) — убрать, договориться, эскалировать.

## Зачем это знать

- Код пишется один раз, а читается и поддерживается многократно — практики оптимизируют именно это.
- Хорошие процессы распространяют знания по команде и снижают bus factor.
- Принятые решения фиксируют в [ADR](architecture-decisions/index.md), а контроль
  [техдолга](tech-debt/index.md) сохраняет скорость разработки на длинной дистанции.
- Связано с [operational-excellence](../operational-excellence/index.md) и
  [development-methodology](../fundamentals/development-methodology/index.md).
