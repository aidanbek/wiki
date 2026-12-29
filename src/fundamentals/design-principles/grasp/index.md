# GRASP (General Responsibility Assignment Software Patterns)

Девять подсказок Крэга Лармана («Applying UML and Patterns», 1997) для вопроса «какому объекту это поручить».
[SOLID](../solid/index.md) чаще помогает оценить готовый код, GRASP — решить, куда положить новый.

## Девять паттернов

| Паттерн | Вопрос | В терминах DDD и Laravel |
|---|---|---|
| [Information Expert](information-expert/index.md) | у кого данные для решения? | метод агрегата или value object |
| [Creator](creator/index.md) | кто создаёт объект? | корень агрегата, именованный конструктор |
| [Controller](controller/index.md) | кто принимает системную операцию? | application service, handler, job |
| [Low Coupling](low-coupling/index.md) | что сломается при изменении? | контракт модуля |
| [High Cohesion](high-cohesion/index.md) | относится ли это к делу класса? | модуль по смыслу |
| [Polymorphism](polymorphism/index.md) | как убрать выбор по типу? | реализации интерфейса, драйверы |
| [Pure Fabrication](pure-fabrication/index.md) | что делать, если эксперт не подходит? | репозиторий, доменный сервис |
| [Indirection](indirection/index.md) | как не связывать двоих напрямую? | ACL, событие, порт |
| [Protected Variations](protected-variations/index.md) | что здесь будет меняться? | порт перед поставщиком |

## Порядок применения

Задача: отменить заказ и вернуть деньги.

1. **Controller:** операцию принимает `CancelOrderHandler`, а не HTTP-контроллер. Её вызовут и консоль, и очередь.
2. **Information Expert:** можно ли отменить, решает `Order`: статус и время у него.
3. **Creator:** запись о возврате создаёт `Order`, у него сумма и валюта.
4. **Pure Fabrication:** сохраняет `OrderRepository`, в бизнесе такого понятия нет.
5. **Protected Variations:** банк скрыт за `RefundGateway`, у другого банка другой протокол.
6. **Indirection:** склад узнаёт об отмене из события, `Order` о нём не знает.

Low Coupling и High Cohesion — не шаги, а проверка каждого из них: если вариант их ухудшает, ищут другой.

## Источники

- [GRASP](https://en.wikipedia.org/wiki/GRASP_(object-oriented_design)) — обзор, книгу Лармана не сверял.
- [Связанность и связность](../coupling-and-cohesion/index.md)
