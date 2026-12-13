# C4 Model

C4 (автор — Simon Brown) — способ рисовать архитектуру набором диаграмм разного масштаба, как карты: страна,
город, квартал. В основе — четыре абстракции (person, software system, container, component) и по диаграмме на
каждый уровень приближения. Модель не привязана к нотации и инструменту: это соглашение о том, *что* рисовать
на каждом уровне, а не о форме прямоугольников.

## Абстракции

- Person — человек или роль, пользующийся системой.
- Software system — верхний уровень абстракции: то, что даёт ценность пользователям; состоит из одного или
  нескольких containers. Граница часто совпадает с тем, что строит и чем владеет одна команда. Bounded context,
  продуктовый домен или команда сами по себе software system не являются.
- Container — «runtime boundary вокруг исполняемого кода или хранимых данных»: приложение или хранилище,
  которое должно быть запущено, чтобы система работала. Серверное веб-приложение, SPA в браузере, мобильное
  приложение, консольный воркер, serverless-функция, база данных, blob-хранилище. Это не Docker-контейнер:
  способ развёртывания — отдельный вопрос.
- Component — группа связанной функциональности за чётким интерфейсом внутри container. Компонент не
  развёртывается отдельно: единица развёртывания — container.

Граница между container и component — граница процесса. Два модуля в одном процессе — компоненты; клиентская и
серверная части — два containers, потому что общаются по сети (например, JSON по HTTPS).

Очереди и топики: c4model.com советует не рисовать брокер одним прямоугольником-хабом — он скрывает, кто с кем
связан. Каждую очередь или топик показывают отдельным container (как хранилище сообщений) либо, для связи
точка-точка, убирают в подпись стрелки («через очередь X»).

## Четыре уровня

| Уровень | Область | Что показывать | Для кого | Рекомендация c4model.com |
|---------|---------|----------------|----------|--------------------------|
| 1. System context | одна система | систему в центре, людей и внешние системы, напрямую с ней связанные; без технологий и протоколов | все, включая нетехнических | для всех команд |
| 2. Container | одна система | её containers, технологии, протоколы между ними; людей и внешние системы, связанные с containers | технические люди в команде и вне её, эксплуатация | для всех команд |
| 3. Component | один container | компоненты, их ответственность и технологии | архитекторы и разработчики | только если добавляет ценность |
| 4. Code | один компонент | классы, функции, таблицы (UML, ER) | архитекторы и разработчики | не рекомендуется для долгоживущей документации |

Дополнительные диаграммы: system landscape (все системы организации), dynamic (сценарий во времени),
deployment (как containers разложены по инфраструктуре — по одной на окружение).

Что реально поддерживать. По c4model.com, context и container достаточно большинству команд. Чем ниже
уровень, тем быстрее диаграмма устаревает: уровень 4 в активно меняющемся коде устаревает очень быстро, поэтому
его генерируют из кода по запросу или не делают вовсе. Практичный набор: уровни 1–2 всегда, deployment для
production, component — для одного-двух containers, где внутреннее устройство неочевидно, dynamic — для
сценариев, которые приходится объяснять повторно.

## Нотация

Формы и цвета C4 не предписывает, но требования к подписям есть:

- У диаграммы есть заголовок с типом и областью: «Container diagram for Online Shop».
- У диаграммы есть легенда: что значат формы, цвета, типы линий.
- У каждого элемента указаны имя, тип (Person, Software System, Container, Component) и короткое описание
  ответственности; у container и component — ещё технология.
- Каждая стрелка однонаправленная и подписана; подпись согласована с направлением. Одно слово «Uses» —
  плохая подпись. Между containers указывают технологию или протокол.
- Сокращения понятны всей аудитории диаграммы; цвета используются единообразно на всех диаграммах.

Шаблон подписи элемента и стрелки:

```text
[Container: PHP 8, Laravel]          API ──"Создаёт платёж [JSON/HTTPS]"──▶ Payment Provider
API
Каталог, корзина, заказы
```

Проверка: диаграмму должен понять человек, которому её не объясняли устно.

## Diagrams as code: Structurizr DSL

В Structurizr DSL описывают модель (элементы и связи) один раз, а диаграммы задают как представления (views)
этой модели. Переименование container меняется в одном месте и попадает на все диаграммы; файл лежит в
репозитории и проходит ревью. Пример — system context и container для условного интернет-магазина:

```text
workspace "Online Shop" "Модель условного интернет-магазина" {

    !identifiers hierarchical

    model {
        customer = person "Покупатель" "Ищет товары и оформляет заказы"
        operator = person "Оператор" "Обрабатывает заказы и возвраты"

        payment = softwareSystem "Payment Provider" "Принимает оплату картой" "External"
        delivery = softwareSystem "Delivery Service" "Рассчитывает и выполняет доставку" "External"
        mail = softwareSystem "Email Service" "Отправляет транзакционные письма" "External"

        shop = softwareSystem "Online Shop" "Каталог, корзина, оформление и оплата заказов" {
            web = container "Storefront" "Витрина, корзина, оформление заказа" "Nuxt, SSR"
            backoffice = container "Back Office" "Обработка заказов и возвратов" "Vue SPA"
            api = container "API" "Каталог, корзина, заказы" "PHP 8, Laravel"
            worker = container "Worker" "Письма, индексация, обработка вебхуков" "PHP 8, Laravel Queue"
            db = container "Database" "Товары, заказы, пользователи" "PostgreSQL" "Database"
            search = container "Search Index" "Полнотекстовый поиск по каталогу" "Elasticsearch" "Database"
            orderEvents = container "order-events" "Очередь событий заказов" "RabbitMQ" "Queue"
        }

        customer -> shop.web "Ищет товары, оформляет заказ" "HTTPS"
        operator -> shop.backoffice "Обрабатывает заказы" "HTTPS"
        shop.web -> shop.api "Читает каталог, создаёт заказы" "JSON/HTTPS"
        shop.backoffice -> shop.api "Читает и меняет заказы" "JSON/HTTPS"
        shop.api -> shop.db "Читает и пишет данные" "SQL"
        shop.api -> shop.search "Ищет товары" "JSON/HTTPS"
        shop.api -> shop.orderEvents "Публикует события заказов" "AMQP"
        shop.worker -> shop.orderEvents "Забирает события заказов" "AMQP"
        shop.worker -> shop.db "Читает данные для индексации и писем" "SQL"
        shop.worker -> shop.search "Обновляет индекс" "JSON/HTTPS"
        shop.worker -> mail "Отправляет письма о заказе" "JSON/HTTPS"
        shop.api -> payment "Создаёт платёж" "JSON/HTTPS"
        payment -> shop.api "Сообщает результат оплаты" "Webhook, JSON/HTTPS"
        shop.api -> delivery "Запрашивает стоимость и создаёт доставку" "JSON/HTTPS"
    }

    views {
        systemContext shop "SystemContext" "System Context diagram for Online Shop" {
            include *
            autoLayout lr
        }

        container shop "Containers" "Container diagram for Online Shop" {
            include *
            autoLayout lr
        }

        styles {
            element "Person" {
                shape Person
            }
            element "External" {
                background #999999
                color #ffffff
            }
            element "Database" {
                shape Cylinder
            }
            element "Queue" {
                shape Pipe
            }
        }
    }
}
```

Разбор:

- Синтаксис элементов: `person <name> [description] [tags]`, `softwareSystem <name> [description] [tags]`,
  `container <name> [description] [technology] [tags]`; связь — `<a> -> <b> [description] [technology]`.
- `!identifiers hierarchical` делает идентификаторы containers вложенными (`shop.api`), иначе имена `api` и
  `db` быстро начинают конфликтовать.
- Связи описаны на уровне containers. Связь «Покупатель → Online Shop» для context-диаграммы DSL выводит сам:
  implied relationships включены по умолчанию (отключаются `!impliedRelationships false`).
- `include *` на context-view — система в фокусе плюс напрямую связанные люди и системы; на container-view —
  её containers и их внешние соседи.
- Ключи views (`"SystemContext"`, `"Containers"`) заданы явно: справочник предупреждает, что автоматически
  сгенерированные ключи нестабильны.
- Теги `External`, `Database`, `Queue` — пользовательские, по ним в `styles` назначены цвет и форма. Теги
  `Person`, `Software System`, `Container` элементы получают автоматически.
- Очередь `order-events` показана отдельным container, а не прямоугольником «RabbitMQ».

Пример сверен с справочником языка на docs.structurizr.com (версия бинарников на странице — v2026.09.19),
но не запускался: Structurizr локально не установлен. Перед использованием стоит прогнать команду `validate`
из состава Structurizr.

### Разбиение на файлы: `!include`

Один `workspace.dsl` на систему из десятка containers разрастается до сотен строк, и любые две ветки
конфликтуют в нём при merge. Директива `!include <file|directory|url>` подставляет в это место текст другого
источника:

| Аргумент | Что подключается | Ограничение |
|----------|------------------|-------------|
| файл | один DSL-фрагмент | путь относительный; файл лежит в каталоге родительского файла или глубже |
| каталог | все DSL-файлы каталога | то же правило пути; порядок — «как файлы обнаружены», сортировка не обещана |
| URL | один DSL-файл | только HTTPS |

```text
workspace "Online Shop" "Модель условного интернет-магазина" {

    !identifiers hierarchical

    model {
        !include model/people.dsl
        !include model/external-systems.dsl
        !include model/shop.dsl
        !include model/relationships.dsl
    }

    views {
        !include views/shop.dsl
        !include https://example.com/structurizr/styles.dsl
    }
}
```

Что из этого следует:

- Содержимое подставляется как текст, а не как модуль. Фрагмент — не самостоятельный workspace: в
  `model/shop.dsl` лежит только блок `shop = softwareSystem ... { ... }`, без обёрток `workspace` и `model`.
  Отдельно такой файл не валидируется — проверяют корневой `workspace.dsl`.
- Область видимости общая. Идентификатор, объявленный в `people.dsl`, доступен в `relationships.dsl`, и
  порядок подключения значим: элемент должен быть объявлен раньше связи, которая на него ссылается. Поэтому
  файлы перечисляют явно, а каталогом подключают только независимые друг от друга фрагменты (например, по
  файлу на view).
- Выйти из каталога родительского файла (`../shared/styles.dsl`) нельзя. Общие для нескольких репозиториев
  стили и темы подключают по HTTPS-URL либо копируют; сборка при этом начинает зависеть от доступности URL.
- Типичное деление: люди и внешние системы; по файлу на software system; связи между системами; views; стили.
  Связи внутри системы удобнее держать в её файле — тогда команда правит один файл.

`!include` решает задачу «один workspace, много файлов». Когда нужно несколько workspace поверх общей модели
(landscape всей компании и детальные workspace команд), используют `workspace extends <файл|url> { ... }`:
дочерний workspace видит идентификаторы родителя и дополняет существующий элемент через `!element <id> { ... }`.
Пример с `!include` сверен со справочником и тоже не запускался.

## C4 и ADR

Диаграмма отвечает на вопрос «как устроено», [ADR](../architecture-decisions/index.md) — «почему так». Связки,
которые работают:

- Изменение, которое меняет диаграмму уровня 1–2 (новый container, новая внешняя система, смена протокола),
  почти всегда заслуживает ADR; диаграмму и ADR правят в одном merge request.
- В Structurizr каталог ADR подключают к модели директивой `!adrs <path>` — на уровне workspace, системы или
  container, тогда решения видны рядом с элементом, к которому относятся.
- В тексте ADR и [RFC](../rfc/index.md) ссылаются на элементы теми же именами, что и в модели: единый словарь
  важнее красивой картинки.

## Типичные ошибки

- Смешение уровней: на одной диаграмме системы, containers и классы. Симптом — диаграмму невозможно назвать по
  шаблону «тип + область».
- Container понят как Docker-контейнер или pod: на диаграмме оказываются реплики, sidecar и балансировщики.
  Это содержание deployment-диаграммы.
- Брокер сообщений или «шина» одним блоком в центре: видно, что все связаны с шиной, и не видно, кто кому
  что отправляет.
- Стрелки без подписей или с подписью «uses»; двунаправленные стрелки, скрывающие, кто инициатор.
- Нет легенды и типов элементов: читателю приходится угадывать, что значит цвет.
- Библиотека или общий пакет нарисованы как container. Container — runtime-конструкция; пакеты (JAR, DLL,
  composer-пакет) лишь организуют код внутри приложений.
- Диаграммы в графическом редакторе без модели: одно переименование приходится повторять на каждой картинке, и
  они расходятся.
- Попытка поддерживать уровни 3–4 для всей системы вручную — они устаревают быстрее, чем их читают.

## Связанные страницы

- [ADR](../architecture-decisions/index.md) и [RFC](../rfc/index.md) — запись решений, которые стоят за
  диаграммами.
- [Documentation](../documentation/index.md) — docs-as-code и место диаграмм среди видов документации.
- [Strategic Design](../../fundamentals/app-architecture/ddd/strategic-design/index.md) — карта контекстов
  описывает модели и отношения команд, а C4 — исполняемые части; bounded context не равен software system,
  хотя границы нередко проводят рядом.
- [App Architecture](../../fundamentals/app-architecture/index.md) — стили, которые диаграммы изображают.

## Источники

- [C4 model, главная](https://c4model.com/)
- [C4 model, Software system](https://c4model.com/abstractions/software-system),
  [Container](https://c4model.com/abstractions/container),
  [Component](https://c4model.com/abstractions/component)
- [C4 model, диаграммы: system context](https://c4model.com/diagrams/system-context),
  [container](https://c4model.com/diagrams/container), [component](https://c4model.com/diagrams/component),
  [code](https://c4model.com/diagrams/code)
- [C4 model, Notation](https://c4model.com/diagrams/notation)
- [C4 model, Queues and topics](https://c4model.com/abstractions/queues-and-topics)
- [Structurizr DSL, Language reference](https://docs.structurizr.com/dsl/language)
- [Structurizr DSL, Implied relationships](https://docs.structurizr.com/dsl/cookbook/implied-relationships/)
- [Structurizr DSL, Includes](https://docs.structurizr.com/dsl/includes)
- [Structurizr DSL, Workspace extension](https://docs.structurizr.com/dsl/cookbook/workspace-extension/)
