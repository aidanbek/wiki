# PHP

Интерпретируемый язык, заточенный под веб-бэкенд. Модель «shared-nothing»: каждый HTTP-запрос исполняется в чистом
окружении, состояние не живёт между запросами — это упрощает горизонтальное масштабирование. Современные версии (8.x)
дают строгую типизацию, JIT, атрибуты и заметный прирост производительности относительно 5.x/7.0. На декабрь 2026
актуальны 8.5 и 8.6 (вышла 19.11.2026); 8.2 теряет security-поддержку 31.12.2026.

## Модель исполнения

- Запрос → инициализация → выполнение скрипта → отдача ответа → сброс состояния.
- FPM (FastCGI Process Manager) держит пул воркеров; долгоживущие рантаймы (Swoole, RoadRunner, FrankenPHP) ломают
  shared-nothing ради производительности и persistent-соединений.
- Opcache кэширует скомпилированный байт-код, JIT (8.0+) ускоряет CPU-bound участки.
- Настройки FPM и OPcache, расчёт `pm.max_children`, поведение долгоживущих процессов — в [Runtime](runtime/index.md).

## Типизация и язык

- Динамическая по умолчанию, но с скалярными type hints, `declare(strict_types=1)`, union/intersection-типами,
  enum, readonly-свойствами, named arguments.
- Дальше по версиям: readonly-классы и DNF-типы (8.2), типизированные константы и `#[\Override]` (8.3), property hooks,
  asymmetric visibility и lazy objects (8.4), pipe-оператор `|>` и `clone with` (8.5), partial function application (8.6).
- Композер (Composer) — пакетный менеджер; PSR-стандарты задают автозагрузку и совместимость библиотек.
- Примеры по версиям и список deprecated — в [Modern PHP](modern-php/index.md).

## Разделы

- [Basics](basics/index.md) — система типов, магические методы и базовая семантика языка.
- [OOP](oop/index.md) — классы, интерфейсы, трейты, поздняя статическая привязка.
- [SPL](spl/index.md) — Standard PHP Library: структуры данных, итераторы, интерфейсы.
- [Modern PHP](modern-php/index.md) — возможности 8.0–8.6 с примерами: enum, readonly, property hooks, pipe
  operator, partial application; что объявлено deprecated.
- [Runtime](runtime/index.md) — PHP-FPM, OPcache, JIT, Octane/FrankenPHP/RoadRunner/Swoole, воркеры очередей.
- [Composer](composer/index.md) — lock-файл, ограничения версий, автозагрузка, приватные репозитории, audit,
  разбор конфликтов зависимостей.
- [Static Analysis](static-analysis/index.md) — PHPStan (уровни, baseline, generics в PHPDoc), Larastan, Rector,
  PHP-CS-Fixer и Pint.
- [Frameworks](frameworks/index.md) — Laravel, Symfony и экосистема.
- [Laravel](laravel/index.md) — service container, Eloquent, очереди, Octane.
- [Standards](standards/index.md) — PSR и стиль кода.

Переход на Go: [PHP → Go](../go/php-to-go/index.md) — карта соответствий и привычки PHP, которые там мешают.

## Подводные камни

- Историческая непоследовательность стандартной библиотеки (порядок аргументов, именование).
- Без `strict_types` неявные приведения типов скрывают баги.
- Долгоживущие рантаймы требуют осторожности с глобальным состоянием и утечками памяти.

## См. также

- [PHP Testing](../../testing/php-testing/index.md) — PHPUnit, Pest, тесты в Laravel, Infection.
