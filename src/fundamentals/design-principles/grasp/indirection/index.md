# Indirection

Между двумя объектами ставят посредника, чтобы они не знали друг о друге.

| Посредник | Кого разделяет |
|---|---|
| [Adapter](../../../design-patterns/gof/structural/adapter/index.md) | свой код и чужую библиотеку |
| [ACL](../../../app-architecture/ddd/strategic-design/index.md) | две модели предметной области |
| Событие | того, кто сделал, и того, кто реагирует |
| Очередь | отправителя и получателя во времени |
| Шлюз | клиента и расположение сервисов |

```php
interface ExchangeRates
{
    public function rate(string $from, string $to): float;
}

final class CachedExchangeRates implements ExchangeRates
{
    /** @var array<string, float> */
    private array $cache = [];

    public function __construct(private readonly ExchangeRates $inner)
    {
    }

    public function rate(string $from, string $to): float
    {
        return $this->cache["{$from}:{$to}"] ??= $this->inner->rate($from, $to);
    }
}
```

Вызывающий не знает ни о банке, ни о кэше. Кэш здесь живёт, пока жив объект: в долгом воркере курс устареет.

## Цена

Каждый посредник — ещё один файл на пути чтения и ещё одно место, где искать ошибку. Хороший посредник что-то делает:
переводит модель, прячет протокол, добавляет поведение. Если он только передаёт вызов дальше с теми же аргументами, его
убирают.

[Protected Variations](../protected-variations/index.md) отвечает, где посредник нужен.
