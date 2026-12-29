# Паттерны приложения (PoEAA)

Паттерны из книги Фаулера «Patterns of Enterprise Application Architecture»: где держать логику, как связать объекты с
таблицами и что передавать между слоями.

## Где живёт логика

| Паттерн | Как выглядит | Когда |
|---|---|---|
| Transaction Script | процедура на операцию: прочитал, посчитал, записал | правил мало |
| Domain Model | объекты с данными и поведением | правил много, они переплетены |
| Table Module | один объект на таблицу | в PHP почти не встречается |
| Service Layer | граница приложения: набор операций, транзакция, ответ | входов несколько |

Начинать с Transaction Script нормально. Повод перейти к модели — одно и то же условие в третьем скрипте.

Service Layer бывает тонким (логика в модели) и толстым (модель анемична). Тонкий — это application service из
[тактического DDD](../../../app-architecture/ddd/tactical-in-practice/index.md).

## Как связать объекты с таблицами

| | Active Record | Data Mapper |
|---|---|---|
| Кто умеет сохранять | сам объект | отдельный класс |
| Знает ли объект о базе | да | нет |
| Форма объекта | повторяет таблицу | любая |
| В PHP | Eloquent | Doctrine |
| Цена | правила и таблица меняются вместе | маппинг, больше кода |

Как совместить Eloquent с отдельной моделью, разобрано там же.

## Unit of Work и Identity Map

**Identity Map** выдаёт один объект на одну строку. **Unit of Work** помнит, что изменилось за операцию, и записывает всё
одной транзакцией. В Doctrine это делает `EntityManager::flush()`.

В Eloquent нет ни того ни другого:

```php
$a = CartRecord::find('c1');
$b = CartRecord::find('c1');

$a->items++;
$a->save();
$b->items++;
$b->save();
```

При исходном нуле в базе останется 1: `$a` и `$b` — разные объекты, второй записал старое значение плюс один.

| Что даёт Unit of Work | Чем заменить в Eloquent |
|---|---|
| Одна транзакция | `DB::transaction()` в сценарии |
| Запись только изменённого | `save()` сам сравнивает атрибуты и без изменений запрос не шлёт |
| Один объект на строку | передавать модель, а не искать заново |
| Защита от чужих изменений | `lockForUpdate()` или колонка версии |

После отката транзакции модель в памяти не возвращается назад. Проверка: `items` записали как 5, транзакция откатилась, а
`$a->items` всё ещё 5 и `isDirty()` отвечает `false`. Повторный `save()` ничего не отправит. Поэтому при повторе операции
модель читают заново.

## DTO

Объект только с данными, который переносит их через границу. У Фаулера смысл был в сокращении удалённых вызовов, сейчас
DTO чаще нужен ради типов вместо массива.

```php
final readonly class PlaceOrderInput
{
    /** @param list<array{offer_id: int, quantity: int}> $items */
    public function __construct(
        public int $customerId,
        public array $items,
        public ?string $comment,
    ) {
    }
}
```

| | DTO | Value object | Entity |
|---|---|---|---|
| Правила | нет, максимум формат | есть | есть |
| Идентичность | нет | нет | есть |
| Где | на границе | в домене | в домене |

- DTO нужен на входе в сценарий, в контракте модуля, при разборе чужого ответа.
- Между двумя своими методами он обычно лишний.
- Один DTO на вход и на выход связывает два контракта: поле, нужное в ответе, появится и в запросе.

## Specification

Правило «подходит ли объект» отдельным классом. Код и тест на совпадение с SQL — в
[тактическом DDD](../../../app-architecture/ddd/tactical-in-practice/index.md).

## Между сервисами

| Паттерн | Зачем |
|---|---|
| [Transactional Outbox](../../../../distributed-systems/distributed-transactions/outbox/index.md) | сохранить данные и событие вместе |
| [Идемпотентный потребитель](../../../../distributed-systems/distributed-transactions/idempotent-consumer/index.md) | пережить дубль |
| [Saga](../../../../distributed-systems/distributed-transactions/saga-pattern/index.md) | процесс из нескольких транзакций |
| Gateway | спрятать чужой API за своим интерфейсом |

## Проверка примеров

Поведение Eloquent проверено тестами на Laravel 13.49 и PostgreSQL 17. Doctrine описана по памяти.

## Источники

- [Martin Fowler, Unit of Work](https://martinfowler.com/eaaCatalog/unitOfWork.html)
- [Martin Fowler, Identity Map](https://martinfowler.com/eaaCatalog/identityMap.html)
- [Martin Fowler, Service Layer](https://martinfowler.com/eaaCatalog/serviceLayer.html)
- [Martin Fowler, Data Transfer Object](https://martinfowler.com/eaaCatalog/dataTransferObject.html)
- [Martin Fowler, Active Record](https://martinfowler.com/eaaCatalog/activeRecord.html)
