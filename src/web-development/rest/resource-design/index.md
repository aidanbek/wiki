# Проектирование ресурсов

Правила, по которым REST-эндпоинты получают адреса, параметры и поведение при записи: именование и вложенность,
фильтрация и выбор полей, PUT против PATCH, длительные и массовые операции, конкурентные обновления. Пагинация,
версионирование, ключи идемпотентности, лимиты и формат ошибок вынесены в [API Design](../../api-design/index.md).

Сверено с RFC 9110, RFC 7396, RFC 6902, RFC 5789, спецификацией JSON:API 1.1 и документацией Laravel 13.x
(декабрь 2026). Код на странице не запускался.

## Именование и вложенность

| Правило | Так | Не так |
|---|---|---|
| коллекция — существительное во множественном числе | `/orders`, `/orders/8841` | `/order/8841`, `/getOrders` |
| слова в пути через дефис, нижний регистр | `/pickup-points` | `/pickupPoints`, `/Pickup_Points` |
| действие задаёт метод | `DELETE /orders/8841` | `POST /orders/8841/delete` |
| единственный экземпляр — без идентификатора | `/me`, `/cart` | `/users/current` и `/users/{id}` с разной логикой |
| формат — через `Accept` | `GET /reports/7` + `Accept: text/csv` | `/reports/7.csv` рядом с `/reports/7` |
| один стиль имён полей во всём API | `created_at` везде | `created_at` и `updatedAt` |

Вложенность выражает владение: дочерний ресурс не существует без родителя и идентифицируется в его пределах.

```http
GET /orders/8841/items
POST /orders/8841/items
GET /orders/8841/items/3
```

- Глубже одного уровня вложенность не нужна: `/merchants/12/orders/8841/items/3` требует от клиента знать
  всю цепочку и проверять её согласованность на сервере. Если у ресурса есть глобальный идентификатор,
  он доступен по короткому адресу `/order-items/90412`, а вложенный маршрут остаётся для списка.
- Вложенный маршрут обязывает проверять принадлежность: `GET /orders/8841/items/3`, где позиция 3 относится
  к другому заказу, — `404`. В Laravel это scoped bindings (`->scopeBindings()`); без них получается IDOR.
- Связь «многие ко многим» — фильтр, а не вложенность: `/products?category=brakes`.

Действия вне CRUD:

| Вариант | Пример | Когда |
|---|---|---|
| ресурс-результат | `POST /orders/8841/cancellation` с причиной в теле | у действия есть свои данные, история, статус |
| изменение поля состояния | `PATCH /orders/8841` с `{"status":"cancelled"}` | переход прост и не имеет параметров |
| действие над коллекцией | `POST /orders/8841/items:reorder` или `/orders/8841/reorder` | ни один ресурс не подходит; глагол допустим как исключение |

Идентификаторы в URL — непрозрачные для клиента. Последовательные числа раскрывают объём данных и упрощают
перебор; для публичных ресурсов берут UUID или ULID либо отдельный публичный идентификатор.

## Фильтрация, сортировка, выбор полей

```http
GET /api/v1/orders?status=paid,shipped&created_after=2026-12-01T00:00:00Z&sort=-created_at,id
    &fields[orders]=id,status,total&include=customer&page[size]=50 HTTP/1.1
Host: api.example.com
Accept: application/json
```

Запрос записан в две строки для читаемости; в сообщении это одна строка.

| Задача | Соглашение | Замечания |
|---|---|---|
| равенство | `?status=paid` | несколько значений — через запятую или `status[]=` |
| диапазон | `created_after`, `created_before`, `price_min` | либо операторы `filter[price][gte]=1000`; один стиль на API |
| поиск | `?q=колодки` | отдельно от точных фильтров |
| сортировка | `?sort=-created_at,id` | минус — убывание; последним всегда уникальное поле |
| выбор полей | `?fields[orders]=id,status` | sparse fieldsets из JSON:API |
| связанные ресурсы | `?include=customer,items` | ограниченный список и глубина |

Что проверять:

- Поля фильтра и сортировки — только из белого списка. Произвольное имя, подставленное в `orderBy`, даёт
  SQL-инъекцию через идентификатор либо сортировку по неиндексированной колонке.
- Неизвестный параметр — `400`. Молчаливое игнорирование опечатки `?stauts=paid` возвращает клиенту весь
  список, и он считает фильтр применённым.
- Сортировка без уникального завершающего поля делает пагинацию нестабильной: строки с равным значением
  меняются местами между страницами.
- `include` без ограничений повторяет проблемы GraphQL: N+1 и ответы произвольного размера.
- Выбор полей меняет представление, поэтому участвует в ключе кэша. Параметры нормализуют (порядок, регистр),
  иначе один и тот же запрос занимает десятки записей в кэше.
- Длина URL ограничена посредниками (типичный предел буфера — 8 КБ). Фильтр, который в него не помещается,
  отправляют методом QUERY либо создают ресурс поиска (`POST /searches`), см.
  [методы](../../http/methods-and-status-codes/index.md#свойства-методов).

Постраничная выдача — в [Pagination](../../api-design/pagination/index.md).

## PUT и PATCH

PUT заменяет представление целиком: поле, отсутствующее в запросе, сбрасывается в значение по умолчанию.
PATCH применяет к ресурсу описание изменений, формат которого задаёт `Content-Type`.

| | PUT | PATCH + JSON Merge Patch | PATCH + JSON Patch |
|---|---|---|---|
| спецификация | RFC 9110 | RFC 7396 | RFC 6902 |
| `Content-Type` | `application/json` | `application/merge-patch+json` | `application/json-patch+json` |
| тело | полное представление | фрагмент с изменяемыми полями | массив операций |
| идемпотентность | да | да по построению | зависит от операций |
| удалить поле | не прислать | `null` | `remove` |
| записать `null` | да | невозможно | да |
| изменить элемент массива | весь массив | весь массив | по индексу |
| условие в запросе | `If-Match` | `If-Match` | `If-Match`, операция `test` |

JSON Merge Patch:

```http
PATCH /api/v1/products/1042 HTTP/1.1
Host: api.example.com
Content-Type: application/merge-patch+json
If-Match: "7"

{"price":23000,"discount":null,"dimensions":{"weight":1.2}}
```

`price` заменяется, `discount` удаляется, во вложенном объекте `dimensions` меняется только `weight`. Массив
заменяется целиком; отличить «записать `null`» от «удалить» формат не позволяет.

JSON Patch:

```http
PATCH /api/v1/products/1042 HTTP/1.1
Host: api.example.com
Content-Type: application/json-patch+json

[
  {"op":"test","path":"/status","value":"draft"},
  {"op":"replace","path":"/price","value":23000},
  {"op":"add","path":"/tags/-","value":"brakes"},
  {"op":"remove","path":"/discount"}
]
```

Операции (`add`, `remove`, `replace`, `move`, `copy`, `test`) применяются по порядку и атомарно: при неудаче
любой из них, включая `test`, ресурс не меняется.

Как выбирать:

- PUT — для небольших ресурсов, которые клиент всегда держит целиком (настройки, конфигурация), и для
  создания с идентификатором, заданным клиентом.
- Merge Patch — вариант по умолчанию для частичного обновления; его же фактически реализуют API, принимающие
  PATCH с `application/json`. Тип лучше объявить явно и отклонять остальные кодом `415` с заголовком
  `Accept-Patch`.
- JSON Patch — когда нужны операции над элементами массива или проверка условий; цена — сложность валидации
  и авторизации каждого пути.

В Laravel типичная ошибка PATCH — обращение с отсутствующим полем как с `null`. Правило `sometimes` валидирует
поле только при его наличии, а `validated()` возвращает только присланные ключи:

```php
final class UpdateProductRequest extends FormRequest
{
    public function rules(): array
    {
        return [
            'name' => ['sometimes', 'required', 'string', 'max:255'],
            'price' => ['sometimes', 'required', 'integer', 'min:0'],
            'discount' => ['sometimes', 'nullable', 'integer', 'between:0,90'],
        ];
    }
}
```

Глобальный middleware `ConvertEmptyStringsToNull` превращает пустую строку в `null`, поэтому для Merge Patch
`""` и `null` на входе неразличимы.

## Длительные операции

Операцию, которая не укладывается в таймаут запроса (экспорт, импорт прайс-листа, пересчёт), оформляют как
ресурс: запрос создаёт операцию и сразу возвращает `202`, клиент следит за её состоянием.

```http
POST /api/v1/exports HTTP/1.1
Host: api.example.com
Content-Type: application/json
Idempotency-Key: 6f1c7b1e-5d0a-4a8e-9d53-0f5a0a2c9b11

{"type":"orders","period":{"from":"2026-11-01","to":"2026-11-30"}}
```

```http
HTTP/1.1 202 Accepted
Location: /api/v1/operations/01JF3K9V7Q
Retry-After: 5
Content-Type: application/json

{"id":"01JF3K9V7Q","status":"pending","created_at":"2026-12-13T09:15:02Z"}
```

```http
GET /api/v1/operations/01JF3K9V7Q HTTP/1.1
Host: api.example.com
```

```http
HTTP/1.1 200 OK
Content-Type: application/json
Retry-After: 5

{"id":"01JF3K9V7Q","status":"running","progress":{"done":1200,"total":5400}}
```

По завершении тот же адрес отдаёт итог:

```http
HTTP/1.1 200 OK
Content-Type: application/json

{"id":"01JF3K9V7Q","status":"succeeded","result":{"href":"/api/v1/exports/551"},"finished_at":"2026-12-13T09:16:40Z"}
```

| Вопрос | Решение |
|---|---|
| состояния | `pending`, `running`, `succeeded`, `failed`, `cancelled`; набор конечный и документированный |
| код ресурса статуса | всегда `200`, пока операция существует; исход — в поле `status`. Вариант — `303` на результат после успеха |
| ошибка операции | `status: failed` и объект ошибки в формате Problem Details внутри тела; HTTP-код остаётся `200` |
| частота опроса | `Retry-After` в каждом ответе; клиент соблюдает его и добавляет jitter |
| отмена | `DELETE /operations/{id}` или `POST /operations/{id}/cancellation`; `409`, если уже завершена |
| повтор POST | ключ идемпотентности возвращает ту же операцию, а не создаёт вторую |
| срок жизни | операция и результат хранятся ограниченное время, затем `404` или `410` |
| уведомление вместо опроса | webhook или SSE поверх той же модели |

`202` без `Location` и ресурса статуса — «отправлено в очередь, дальше не знаем»; клиент начинает опрашивать
целевой ресурс наугад. Серверная часть — задача в очереди, см.
[Laravel Queues](../../../languages/php/laravel/queues/index.md); доставка уведомлений — в
[Webhooks](../../webhooks/index.md).

## Массовые операции

N запросов по одному — это N проходов через авторизацию и N транзакций; массовый эндпоинт нужен, когда
клиент регулярно меняет десятки и сотни объектов.

| Вариант | Запрос | Ответ | Когда |
|---|---|---|---|
| всё или ничего | `POST /offers/batch`, массив в теле | `200` / `201` либо `422` с индексами ошибочных элементов | элементы связаны, частичный результат бессмыслен |
| частичный успех | то же | `207 Multi-Status` или `200` с результатом по каждому элементу | элементы независимы (импорт офферов) |
| асинхронный | то же | `202` и ресурс операции | больше нескольких сотен элементов или тяжёлая обработка |

```http
HTTP/1.1 207 Multi-Status
Content-Type: application/json

{"results":[
  {"index":0,"status":201,"id":7001},
  {"index":1,"status":422,"error":{"title":"Validation failed","errors":{"price":["must be positive"]}}},
  {"index":2,"status":201,"id":7002}
]}
```

- Режим выбирают один раз и документируют. Клиент, который видит `200` и не читает массив результатов,
  теряет ошибки — это главный довод за «всё или ничего» там, где оно возможно.
- `207` определён в WebDAV (RFC 4918) с XML-телом; в JSON API его используют по аналогии. Мониторинг по коду
  такой ответ считает успехом, поэтому долю отказов внутри пакета выводят отдельной метрикой.
- Ограничение размера пакета обязательно; превышение — `413` или `422`.
- Элементы связывают с результатами по индексу или клиентскому идентификатору, не по порядку «как получилось».
- Повтор пакета после таймаута должен быть безопасен: ключ идемпотентности на пакет или естественный ключ
  у каждого элемента (upsert).
- Массовое удаление по фильтру (`DELETE /offers?merchant_id=12`) опасно опечаткой в параметре; надёжнее
  `POST /offers/batch-delete` с явным списком идентификаторов.

## Конкурентные обновления

Двое прочитали товар версии 7, оба отправили изменения — вторая запись молча затирает первую. Защита —
[условный запрос](../../http/methods-and-status-codes/index.md#условные-запросы): `GET` отдаёт `ETag`,
запись присылает его в `If-Match`, сервер отвечает `412`, если версия ушла вперёд, и `428`, если условия нет.

ETag строится из счётчика версии в строке таблицы. Проверка и запись выполняются одним оператором:

```sql
UPDATE products
SET name = $1, price = $2, version = version + 1, updated_at = now()
WHERE id = $3 AND version = $4;
```

Ноль затронутых строк означает, что версия изменилась (или строки нет).

```php
final class ProductController
{
    public function show(Product $product): JsonResponse
    {
        return response()
            ->json($product)
            ->setEtag((string) $product->version);
    }

    public function update(UpdateProductRequest $request, Product $product): JsonResponse
    {
        $ifMatch = $request->header('If-Match');

        if ($ifMatch === null) {
            abort(428, 'If-Match header is required.');
        }

        $expected = (int) trim($ifMatch, '"');

        $affected = Product::query()
            ->whereKey($product->getKey())
            ->where('version', $expected)
            ->update([...$request->validated(), 'version' => $expected + 1]);

        if ($affected === 0) {
            abort(412, 'Resource was modified.');
        }

        return response()
            ->json($product->refresh())
            ->setEtag((string) ($expected + 1));
    }
}
```

Пояснения к коду:

- `setEtag()` оборачивает значение в кавычки и выставляет сильный валидатор. Слабый `W/"7"` из `If-Match`
  после `trim` даст `0` и не совпадёт ни с одной версией — это и требуется: `If-Match` сравнивает строго.
- Пример принимает один ETag. Список (`If-Match: "6", "7"`) и `*` нужно разбирать отдельно, если клиенты
  их присылают.
- `update()` через построитель запросов не вызывает события модели; если на них завязана логика, версию
  проверяют внутри транзакции с `lockForUpdate()`.
- Ответ на успешную запись несёт новый `ETag`, чтобы клиент мог продолжить редактирование без повторного `GET`.
- `updated_at` вместо счётчика — слабее: точность до секунды или микросекунды не исключает совпадения, а
  часы узлов расходятся.
- Сжатие на прокси не должно менять ETag, см. [сжатие](../../http/headers-and-cookies/index.md#сжатие).

| Подход | Где конфликт обнаруживается | Когда выбирать |
|---|---|---|
| `If-Match` + версия | при записи, клиент получает `412` и решает сам | редактирование людьми, конфликты редки |
| поле `version` в теле | при записи, `409` | клиенты не умеют работать с заголовками |
| пессимистичная блокировка ресурса | при попытке начать редактирование | длинные сеансы правки, конфликт дорог |
| слияние на сервере (last write wins по полям) | не обнаруживается | независимые поля, потеря допустима |

Блокировки на стороне базы — в [блокировках PostgreSQL](../../../databases/relational/postgres/locks/index.md)
и [MVCC](../../../databases/relational/postgres/mvcc/index.md).

## См. также

- [REST](../index.md) — ограничения стиля, уровни зрелости, выбор между REST, RPC и GraphQL.
- [Методы и коды состояния](../../http/methods-and-status-codes/index.md),
  [заголовки и cookie](../../http/headers-and-cookies/index.md).
- [Pagination](../../api-design/pagination/index.md), [Versioning](../../api-design/versioning/index.md),
  [Idempotency Keys](../../api-design/idempotency/index.md),
  [Rate Limiting](../../api-design/rate-limiting/index.md),
  [Problem Details](../../api-design/problem-details/index.md),
  [OpenAPI](../../api-design/documentation/open-api/index.md).
- [Webhooks](../../webhooks/index.md), [Authorization](../../../security/application-security/authorization/index.md).

## Источники

- [RFC 9110: HTTP Semantics — PUT](https://www.rfc-editor.org/rfc/rfc9110.html#name-put)
- [RFC 5789: PATCH Method for HTTP](https://www.rfc-editor.org/rfc/rfc5789.html)
- [RFC 7396: JSON Merge Patch](https://www.rfc-editor.org/rfc/rfc7396.html)
- [RFC 6902: JSON Patch](https://www.rfc-editor.org/rfc/rfc6902.html)
- [RFC 4918: WebDAV — 207 Multi-Status](https://www.rfc-editor.org/rfc/rfc4918.html#section-11.1)
- [RFC 6585: Additional HTTP Status Codes — 428](https://www.rfc-editor.org/rfc/rfc6585.html#section-3)
- [JSON:API 1.1 — Fetching Data](https://jsonapi.org/format/#fetching)
- [Laravel 13.x: Validation](https://laravel.com/docs/13.x/validation)
- [Laravel 13.x: Routing — Scoping Implicit Bindings](https://laravel.com/docs/13.x/routing#implicit-model-binding-scoping)
