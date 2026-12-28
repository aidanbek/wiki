# Authorization

Определение того, что может делать уже [аутентифицированный](../authentication/index.md) пользователь. Здесь —
прикладная часть: где и как проверять права в запросе; сами модели доступа описаны в
[Access Control](../../access-control/index.md).

Сверено с документацией Laravel 13.x и OWASP API Security Top 10 2023. Policy, ответы 404 и правило `exists`
проверены тестами на Laravel 13.49 (декабрь 2026).

## Три уровня проверки

| Уровень | Вопрос | Уязвимость в OWASP API Top 10 | Где проверяют |
|---|---|---|---|
| Функция | Можно ли вообще вызывать этот метод | API5 BFLA | Middleware маршрута |
| Объект | Можно ли это с **этим** заказом | API1 BOLA | Policy или условие запроса |
| Поле | Можно ли видеть и менять это поле | API3 BOPLA | FormRequest, Resource |

Пропускают чаще всего второй. BOLA (Broken Object Level Authorization), она же IDOR, — первая в списке: продавец
меняет `/offers/10` на `/offers/11` и правит чужое предложение. UUID вместо чисел усложняет угадывание, но не
заменяет проверку: идентификаторы утекают через ссылки, логи и соседние ответы API.

## Policy в Laravel

```php
final class OfferPolicy
{
    public function update(User $user, Offer $offer): Response
    {
        return $offer->seller_id === $user->seller_id
            ? Response::allow()
            : Response::denyAsNotFound();
    }
}
```

```php
Route::patch('/offers/{offer}', UpdateOfferController::class)
    ->middleware('can:update,offer');
```

В обработчике то же делает `Gate::authorize('update', $offer)`. Laravel находит policy по имени модели; если она не
найдена и gate не определён, доступ запрещён.

`Gate::before` с возвратом `true` для администратора отключает все policy разом, включая правила вроде «нельзя
изменить закрытый заказ». Такие правила — бизнес-инварианты, их место в домене, а не в policy.

### 403 или 404

403 подтверждает, что объект есть. `denyAsNotFound()` отдаёт 404, но тело ответа по умолчанию различается даже при
`APP_DEBUG=false`:

| Случай | Тело |
|---|---|
| Объекта нет | `No query results for model [App\\Models\\Offer] 99` |
| Объект чужой | `Not Found` |

По тексту можно узнать, какие идентификаторы существуют, а заодно имя класса. Поэтому сообщение приводят к одному
виду в `bootstrap/app.php`:

```php
->withExceptions(function (Exceptions $exceptions): void {
    $exceptions->render(function (HttpExceptionInterface $e, Request $request) {
        return $e->getStatusCode() === 404 && $request->expectsJson()
            ? response()->json(['message' => 'Not Found'], 404)
            : null;
    });
})
```

Тип — именно `HttpExceptionInterface`: `denyAsNotFound()` превращается в общий `HttpException` с кодом 404, и обработчик
для `NotFoundHttpException` его пропустит.

## Проверка в запросе к базе

Надёжнее не загружать чужое вовсе:

```php
$offer = $request->user()->seller->offers()->findOrFail($id);
```

Чужая и отсутствующая запись здесь неразличимы. Так же фильтруют списки: policy проверяет один объект и о выборке
ничего не знает. Для вложенных маршрутов — `scopeBindings()`, чтобы `/sellers/1/offers/20` не вернул предложение
другого продавца.

### Идентификаторы в теле запроса

Их забывают чаще, чем идентификатор в пути:

```php
'offer_id' => ['required', Rule::exists('offers', 'id')],
```

Правило пропускает предложение любого продавца. Нужна область:

```php
'offer_id' => ['required', Rule::exists('offers', 'id')->where('seller_id', $request->user()->seller_id)],
```

То же с массивами в пакетных операциях: проверяется каждый элемент.

## Поля

- На вход — только `$request->validated()`. Набор полей задаёт FormRequest, а `$fillable` остаётся вторым слоем
  (подробнее — в [Eloquent](../../../languages/php/laravel/eloquent/index.md)).
- На выход — явный Resource. Модель, отданная целиком, выдаст закупочную цену или телефон, как только колонка
  появится в таблице.
- `seller_id`, `role`, `status` не берут из тела: владелец известен из сессии, статус меняет отдельная операция.
- Сортировка и фильтры — тоже чтение: сортировка по скрытому полю раскрывает его значения порядком строк.

## Изоляция продавцов

Маркетплейс — многопользовательская система, где арендатор — продавец.

| Способ | Плюс | Чем опасен |
|---|---|---|
| Условие в каждом запросе | Явно | Забудут в одном из ста |
| Global scope в Eloquent | По умолчанию для модели | Не действует на `DB::table()` и сырой SQL; снимается `withoutGlobalScopes()` |
| [RLS в PostgreSQL](../../access-control/row-level-security/index.md) | Действует на любой запрос | Нужны отдельная роль и контекст на транзакцию |

Арендатора определяют один раз на входе — из сессии или токена, никогда из параметра. В
[очередь](../../../languages/php/laravel/queues/index.md) он передаётся в задаче: у воркера нет пользователя, и
scope, завязанный на `Auth::user()`, молча не применится.

Границы проходят и вне базы: ключи кэша содержат `seller_id`, индекс Elasticsearch фильтруется по нему, ссылки на
файлы подписаны.

## Где проверять в распределённой системе

- На шлюзе или BFF — кто пользователь и общий доступ к группе методов.
- В сервисе, владеющем данными, — права на объект. Шлюз не знает, чьё это предложение.
- Доверять отсутствию кнопки в интерфейсе нельзя.

## Тесты

На каждый маршрут с идентификатором — тест от лица чужого пользователя:

```php
public function test_seller_cannot_update_foreign_offer(): void
{
    $offer = Offer::factory()->for(Seller::factory())->create();

    $this->actingAs(User::factory()->for(Seller::factory())->create())
        ->patchJson("/api/offers/{$offer->id}", ['price' => 1])
        ->assertNotFound();
}
```

Полезен и общий тест, который перебирает маршруты и падает, если на маршруте нет `auth` и он не внесён в список
публичных. Он ловит новый эндпоинт без защиты.

## Типичные ошибки

- Проверка есть на `GET`, но не на `PATCH`, экспорте и пакетном методе.
- Роль проверена, владение — нет.
- Идентификатор пользователя взят из тела запроса.
- Ошибка в сервисе прав трактуется как «разрешить». По умолчанию — запрет.
- Отказы [не логируются](../../security-logging/index.md): перебор чужих идентификаторов не видно.

## См. также

- [RBAC](../../access-control/rbac/index.md), [ABAC](../../access-control/abac/index.md),
  [ReBAC](../../access-control/rebac/index.md).
- [OWASP API Security Top 10](../../owasp-top-10/api-security/index.md).
- [Проектирование ресурсов REST](../../../web-development/rest/resource-design/index.md).

## Источники

- [Laravel: Authorization](https://laravel.com/docs/13.x/authorization)
- [OWASP API1:2023 Broken Object Level Authorization](https://owasp.org/API-Security/editions/2023/en/0xa1-broken-object-level-authorization/)
- [OWASP: Authorization Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Authorization_Cheat_Sheet.html)
