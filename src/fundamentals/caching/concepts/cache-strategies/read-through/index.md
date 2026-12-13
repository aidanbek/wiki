# Read-through

Приложение обращается только к кэшу; при промахе кэш сам вызывает загрузчик, сохраняет результат и возвращает
его. От [cache-aside](../cache-aside/index.md) отличается не последовательностью шагов, а тем, кому принадлежит
загрузка: там её пишет каждый вызывающий, здесь она зарегистрирована в кэше один раз.

## Где встречается

| Реализация | Загрузчик |
|---|---|
| встраиваемые кэши JVM (Caffeine `LoadingCache`, Ehcache, Hazelcast `MapLoader`) | функция или класс, заданные при создании кэша |
| CDN, nginx `proxy_cache`, Varnish | запрос на origin |
| буферный кэш СУБД | чтение страницы с диска |
| репозиторий-декоратор в приложении | вызов внутреннего репозитория |

У Redis загрузчиков нет. В PHP read-through получается только как слой в коде: декоратор над репозиторием, за
которым вызывающие не видят ни ключей, ни TTL.

```php
<?php

declare(strict_types=1);

namespace App\Catalog;

use Illuminate\Contracts\Cache\Repository as Cache;

final class CachedCategoryRepository implements CategoryRepository
{
    public function __construct(
        private readonly CategoryRepository $inner,
        private readonly Cache $cache,
    ) {
    }

    public function subtree(int $rootId): array
    {
        return $this->cache->remember(
            "category:subtree:v2:{$rootId}",
            3600,
            fn (): array => $this->inner->subtree($rootId),
        );
    }

    public function save(Category $category): void
    {
        $this->inner->save($category);
        $this->cache->forget("category:subtree:v2:{$category->rootId}");
    }
}
```

Декоратор подставляется привязкой в контейнере; остальной код зависит от `CategoryRepository` и о кэше не знает.
В `save` удаление должно выполняться после коммита, если вызов идёт внутри транзакции (см.
[инвалидация после коммита](../../../db-cache-consistency/index.md)).

## Что даёт единая точка загрузки

- **Объединение одновременных промахов.** Раз загрузчик один, кэш может выполнить его однажды и раздать результат
  всем ожидающим. Так устроены `LoadingCache` в Caffeine и `proxy_cache_lock` в nginx. В декораторе на PHP этого
  нет само собой: процессы не разделяют память, и объединение делают блокировкой в Redis (см.
  [cache stampede](../../../cache-stampede/index.md)).
- **Единые правила.** Ключ, TTL, версия формата, метрики попаданий задаются в одном месте, а не в каждом
  вызове `remember` по коду.
- **Фоновое обновление.** Кэш, знающий загрузчик, может обновлять значение до истечения сам
  ([refresh](../../invalidation/refresh/index.md)).

## Ограничения

- Ключ должен однозначно определять, что загружать. Листинги с фильтрами, выборки с параметрами под эту форму
  ложатся хуже, чем чтение по идентификатору.
- Загрузчик скрыт от вызывающего: недоступность источника превращается в исключение из «чтения кэша», а
  медленная загрузка — в медленное «чтение кэша». Таймауты и поведение при отказе задаются в декораторе.
- Скрытый кэш легко забыть при записи в обход репозитория: массовое обновление запросом, миграция данных,
  другой сервис.
- Холодный старт и гонка чтения с записью те же, что у cache-aside.

## Когда брать

Доступ по ключу к сущности, много мест чтения, одна команда владеет и хранилищем, и кэшем. Если кэшируется
результат, собранный в одном месте кода (страница, отчёт), отдельный слой не нужен — достаточно `remember` на
месте.

## См. также

- [Стратегии: сравнение и выбор](../index.md).
- [Cache-aside](../cache-aside/index.md), [write-through](../write-through/index.md) — обычная пара для записи.
- [Reverse proxy](../../../system-level/reverse-proxy/index.md) — read-through на уровне HTTP.
- [Laravel Cache](../../../laravel-cache/index.md).
