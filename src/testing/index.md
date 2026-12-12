# Testing

Автоматическая проверка того, что код делает то, что нужно, и не ломается при изменениях. Разные уровни и техники дают
разный баланс уверенности, скорости и стоимости сопровождения.

## Разделы

- [Test Strategies](test-strategies/index.md) — что тестировать и насколько подробно (пирамида тестов).
- [TDD](tdd/index.md) — тест пишется до кода, цикл Red-Green-Refactor.
- [BDD](bdd/index.md) — сценарии Given-When-Then как описание поведения.
- [Unit Testing](unit-testing/index.md) — изолированная проверка отдельных модулей.
- [Integration Testing](integration-testing/index.md) — проверка взаимодействия компонентов.
- [E2E Testing](e2e-testing/index.md) — сквозные сценарии глазами пользователя.
- [Contract Testing](contract-testing/index.md) — согласованность контрактов между сервисами.
- [Load Testing](load-testing/index.md) — поведение под нагрузкой.
- [Mocking](mocking/index.md) — подмена зависимостей test doubles.
- [Property-Based Testing](property-based/index.md) — проверка свойств на сгенерированных входах.
- [Fuzzing](fuzzing/index.md) — подача случайных/некорректных данных для поиска падений.
- [Mutation Testing](mutation-testing/index.md) — проверка качества самих тестов.
- [Snapshot Testing](snapshot-testing/index.md) — сравнение вывода с эталоном.
- [PHP Testing](php-testing/index.md) — PHPUnit и Pest, тесты с БД и HTTP в Laravel, фейки, параллельный запуск,
  Infection.

## Зачем это знать

- Тесты — это сеть безопасности, которая даёт смелость рефакторить и быстро катить изменения.
- Главная метрика пользы — defect escape rate (сколько багов утекло в прод), а не процент покрытия.
- Coverage — вторичная метрика: показывает непокрытый код, но не качество тестов; фиксированный процент — не цель,
  качество точнее показывает mutation score (см. [mutation-testing](mutation-testing/index.md)).
- Разные техники ловят разные баги: unit — логику, fuzzing — крайние случаи, mutation — дыры в самих тестах.

## См. также

- [development-methodology](../fundamentals/development-methodology/index.md) — процессные методологии (Agile, Scrum,
  Kanban), внутри которых применяют TDD и BDD.
