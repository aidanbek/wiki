# ReBAC (Relationship-Based Access Control)

Права выводятся из связей между объектами: «Тимур — сотрудник продавца 1, предложение 10 принадлежит продавцу 1,
значит, Тимур его видит». [RBAC](../rbac/index.md) отвечает «какая у тебя роль», ReBAC — «как ты связан с этим
объектом».

Модель ниже проверена командой `fga model test` (OpenFGA CLI, декабрь 2026).

## Откуда взялось

Модель описана в статье Google о Zanzibar — общей системе прав для Drive, YouTube и других продуктов. Открытые
реализации — OpenFGA и SpiceDB. Права хранятся кортежами `объект # отношение @ субъект`.

## Пример

```text
model
  schema 1.1
type user
type seller
  relations
    define owner: [user]
    define manager: [user] or owner
    define viewer: [user] or manager
type offer
  relations
    define seller: [seller]
    define can_edit: manager from seller
    define can_view: viewer from seller
```

| Кортеж | Смысл |
|---|---|
| `seller:1 # owner @ user:aigerim` | Айгерим владеет магазином |
| `seller:1 # viewer @ user:timur` | Тимур — наблюдатель |
| `offer:10 # seller @ seller:1` | Предложение принадлежит магазину |

| Проверка | Ответ |
|---|---|
| `aigerim can_edit offer:10` | да: owner → manager → can_edit |
| `timur can_edit offer:10` | нет |
| `timur can_view offer:10` | да |

Сотруднику выдают один кортеж на магазин, а не права на каждое предложение.

## Сравнение

| | RBAC | [ABAC](../abac/index.md) | ReBAC |
|---|---|---|---|
| Решение по | Роли | Атрибутам и контексту | Пути в графе связей |
| Хорошо для | Функции админки | Время, сумма, регион | Владение, вложенность, совместный доступ |
| Плохо для | «Только свои» | Списков «что мне доступно» | Условий по атрибутам |

Модели сочетают: роль открывает раздел, связь определяет объекты.

## Нужен ли отдельный сервис

Если связи неглубокие и живут в одной базе, ReBAC — это уже обычный внешний ключ и
[policy](../../application-security/authorization/index.md). Маркетплейсу с продавцом и его сотрудниками хватает
таблицы `seller_user` с ролью.

Отдельный сервис оправдан, когда права общие для многих приложений, иерархия глубокая и меняется пользователями. За
это платят:

- **Двойная запись.** Предложение создано в PostgreSQL, кортеж — в сервисе прав. Нужен
  [outbox](../../../distributed-systems/distributed-transactions/outbox/index.md) и сверка.
- **Списки.** «Все доступные мне» с сортировкой и пагинацией — самый трудный запрос: права и данные в разных местах.
- **Согласованность.** Кэш прав может вернуть доступ, только что отозванный. В Zanzibar для этого есть метка версии
  (zookie), в SpiceDB — ZedToken.
- **Доступность.** Сервис прав стоит на пути каждого запроса; при его отказе доступ закрывают.

## Источники

- [Zanzibar: Google's Consistent, Global Authorization System](https://research.google/pubs/zanzibar-googles-consistent-global-authorization-system/)
- [OpenFGA: Concepts](https://openfga.dev/docs/concepts)
- [SpiceDB: документация](https://authzed.com/docs)
