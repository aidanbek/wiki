# Modular Monolith

Один процесс и один деплой, но код разделён на модули с явным публичным API и собственными данными. Границы те же, что у
сервисов, а сети между ними нет.

## Из чего состоит модуль

```text
src/
  Ordering/
    Contract/        публичное: интерфейсы, DTO, события
    Application/
    Domain/
    Infrastructure/
  Stock/
    Contract/
    ...
```

- Чужой модуль видит только `Contract`. Там интерфейсы, DTO из простых типов и события.
- Eloquent-модель в `Contract` не кладут: вместе с ней наружу уходит вся таблица и метод `save()`.
- Модуль режут по [bounded context](../ddd/bounded-contexts/index.md), а не по таблице. Модуль на каждую сущность даёт
  те же связи, только через интерфейсы.

## Проверка границ

```yaml
deptrac:
  paths: [./src]
  layers:
    - name: Ordering
      collectors:
        - type: bool
          must: [{type: classLike, value: '^Shop\\Ordering\\'}]
          must_not: [{type: classLike, value: '^Shop\\Ordering\\Contract\\'}]
    - name: OrderingContract
      collectors: [{type: classLike, value: '^Shop\\Ordering\\Contract\\'}]
    - name: Stock
      collectors:
        - type: bool
          must: [{type: classLike, value: '^Shop\\Stock\\'}]
          must_not: [{type: classLike, value: '^Shop\\Stock\\Contract\\'}]
    - name: StockContract
      collectors: [{type: classLike, value: '^Shop\\Stock\\Contract\\'}]
  ruleset:
    Ordering: [OrderingContract, StockContract]
    Stock: [StockContract, OrderingContract]
    OrderingContract: ~
    StockContract: ~
```

`PlaceOrder` принимает `StockApi` из контракта — это разрешено. Когда тот же класс создаёт `Shop\Stock\Domain\Reserve`,
проверка завершается с кодом 1:

```text
Shop\Ordering\Application\PlaceOrder must not depend on Shop\Stock\Domain\Reserve
```

В старом проекте нарушений сразу будут сотни. Их записывают в baseline и запрещают новые:

```bash
vendor/bin/deptrac analyse --formatter=baseline --output=deptrac.baseline.yaml
```

Файл подключают через `imports`, и дальше он только уменьшается. Deptrac видит классы, но не видит SQL, имена таблиц в
строках и вызовы через `app('stock')`.

## Как модули общаются

| Способ | Согласованность | Когда |
|---|---|---|
| Вызов интерфейса из `Contract` | общая транзакция возможна | нужен ответ сейчас |
| Событие, синхронный слушатель | та же транзакция, ошибка слушателя откатывает всё | правило обязано выполниться вместе |
| Событие после коммита | действие уже сохранено, слушатель может не выполниться | уведомления, сброс кэша |
| Событие через [outbox](../../../distributed-systems/distributed-transactions/outbox/index.md) | доставка гарантирована, но позже | реакция другого модуля, которую нельзя потерять |

В Laravel вторую и третью строку различает интерфейс `ShouldDispatchAfterCommit` на событии. Проверка: внутри
транзакции обычный слушатель сработал сразу, при исключении в нём запись заказа откатилась. Слушатель отложенного события
сработал после коммита, а при откате не вызывался. Если процесс упадёт между коммитом и слушателем, событие пропадёт.

Общая транзакция на два модуля удобна, но держит их вместе: при выделении сервиса её придётся заменять
[сагой](../../../distributed-systems/distributed-transactions/saga-pattern/index.md). Такие места помечают в ADR.

Циклы между модулями (`Ordering` вызывает `Stock`, `Stock` вызывает `Ordering`) разрывают событием: один вызывает, второй
сообщает о факте.

## Изоляция данных

| Уровень | Что запрещено | Цена |
|---|---|---|
| Соглашение: префикс таблиц | ничего технически | держится на ревью |
| Схема на модуль | случайный запрос без имени схемы | миграции знают о схемах |
| Схема и роль на модуль | любой чужой `SELECT`, `JOIN`, внешний ключ | отдельное соединение на модуль, общей транзакции нет |

```sql
CREATE ROLE ordering_app LOGIN;
CREATE ROLE stock_app LOGIN;
CREATE SCHEMA ordering AUTHORIZATION ordering_app;
CREATE SCHEMA stock AUTHORIZATION stock_app;
```

Запрос из `ordering_app` с `JOIN stock.reserves` получает `permission denied for schema stock`. Внешний ключ из `stock` на
`ordering.orders` не создаётся без права на схему и таблицу.

- Чужие данные получают через контракт. Для списков — пачкой: `StockApi::availability(array $offerIds)`, иначе будет N+1.
- Если нужна сортировка или фильтр по чужому полю, модуль хранит свою копию и обновляет её по событиям.
- Отчёты по всем модулям строят в отдельном хранилище или модуле только для чтения.
- Без внешнего ключа целостность проверяет сверка по расписанию.

Обычный выбор — схемы и запрет чужих таблиц на ревью. Отдельные роли вводят для модуля, который собираются выделить.

## Легко ли выделить модуль

Сам по себе модуль сервисом не станет. Готовность проверяют списком:

- [ ] нет чужих таблиц в его запросах и его таблиц в чужих;
- [ ] нет общей транзакции с другим модулем;
- [ ] контракт состоит из простых типов, вызовов немного и они крупные;
- [ ] вызывающий код переживёт таймаут и повтор;
- [ ] есть владелец, который будет дежурить.

Не выполнены первые два пункта — выделение начинается с них.

## Ошибки

| Ошибка | Последствие |
|---|---|
| Модуль `Common` или `Shared` с логикой | все зависят от него, границ нет |
| Контракт повторяет все методы репозитория | граница есть, связность прежняя |
| Проверка только на ревью | через полгода модули связаны снова |
| Модулей больше, чем понятий в бизнесе | половина времени уходит на DTO |

## Проверка примеров

Deptrac 4.7.3 (включая baseline), PostgreSQL 17.11, Laravel 13.49.

## См. также

- [Layered, Onion, Clean](../layered-clean-onion/index.md) — устройство модуля внутри.
- [Роли и права PostgreSQL](../../../databases/relational/postgres/roles-and-privileges/index.md)

## Источники

- [Deptrac, Configuration](https://deptrac.github.io/deptrac/configuration/)
- [Shopify, Under Deconstruction](https://shopify.engineering/shopify-monolith)
