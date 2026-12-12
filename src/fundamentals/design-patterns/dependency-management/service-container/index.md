# Service Container (IoC Container)

Фреймворк, автоматизирующий DI: регистрация зависимостей, разрешение графа и управление их жизненным циклом.

## Как работает

- Регистрация: `container.Register<IRepository, SQLRepository>()`.
- Разрешение: `container.Resolve<UserService>()` — контейнер рекурсивно создаёт все зависимости.
- Lifetime: singleton / transient / scoped (например, на HTTP-запрос).

## Зачем

- Превращает ручной wiring в декларативную конфигурацию; центральное место управления зависимостями.

## Примеры и нюансы

- Autofac, Unity, Ninject (.NET), Spring (Java), Laravel Container (PHP), InversifyJS (TS).
- Злоупотребление = Service Locator с теми же минусами; предпочтительна явная регистрация (см. [dependency-injection](../dependency-injection/index.md),
  [service-locator](../service-locator/index.md)).
- Lifetimes подробнее, composition root — в [dependency-management](../index.md).
- Контейнер Laravel на практике (singleton/scoped, contextual binding, фасады) — в
  [Laravel Service Container](../../../../languages/php/laravel/service-container/index.md).
