# URL Versioning

Версия — сегмент пути: `/api/v1/orders`, `/api/v2/orders`. Самый распространённый способ для публичных API: версию
видно в адресе, в логах доступа, в правилах ingress и в метриках без разбора заголовков. Что считать ломающим
изменением, как объявлять устаревание и отключать версию — в [общей странице о версионировании](../index.md).

## Механика

```http
GET /api/v1/orders/1042 HTTP/1.1
Host: api.example.kz
Accept: application/json
```

```http
GET /api/v2/orders/1042 HTTP/1.1
Host: api.example.kz
Accept: application/json
```

- В пути указывают только мажорную версию. Совместимые изменения выходят внутри неё без смены номера.
- Версия относится ко всему API: `v2` означает новый набор маршрутов, даже если изменился один ресурс.
  Неизменившиеся эндпоинты в `v2` указывают на те же контроллеры, что и в `v1`.
- Запрос без версии (`/api/orders`) лучше отклонять, чем направлять на «последнюю»: иначе выпуск `v3` молча
  переключит клиентов, не указавших версию.
- Ссылки в ответах (`next`, `Location`) генерируются в той же версии, в которой пришёл запрос.

## Маршруты в Laravel

```php
<?php

use App\Http\Controllers\Api\V1;
use App\Http\Controllers\Api\V2;
use Illuminate\Support\Facades\Route;

Route::prefix('v1')->name('v1.')->group(function (): void {
    Route::get('/orders', [V1\OrderController::class, 'index'])->name('orders.index');
    Route::get('/orders/{order}', [V1\OrderController::class, 'show'])->name('orders.show');
    Route::get('/brands', [V1\BrandController::class, 'index'])->name('brands.index');
});

Route::prefix('v2')->name('v2.')->group(function (): void {
    Route::get('/orders', [V2\OrderController::class, 'index'])->name('orders.index');
    Route::get('/orders/{order}', [V2\OrderController::class, 'show'])->name('orders.show');
    Route::get('/brands', [V1\BrandController::class, 'index'])->name('brands.index');
});
```

Список брендов во второй версии не менялся и обслуживается контроллером первой. Имена маршрутов с префиксом версии
нужны, чтобы `route('v2.orders.show', $order)` строил ссылку в нужной версии. Вариант с отдельным файлом маршрутов
на версию и раскладка ресурсов по каталогам — в [общей странице](../index.md).

## Что даёт версия в пути за пределами приложения

- **Маршрутизация.** Ingress может направить `/api/v1/` на отдельный деплоймент со старым кодом, а при отключении
  версии — отдавать 410 без участия приложения.
- **Кэш.** Версия входит в ключ кэша как часть URL; `Vary` не нужен
  ([HTTP-кэширование](../../../../fundamentals/caching/system-level/http-caching/index.md)).
- **Наблюдаемость.** Доля трафика по версиям считается из логов доступа и метрик по шаблону маршрута.
- **Лимиты.** На устаревшую версию можно повесить отдельный, более строгий лимит.

## Ограничения

- URL ресурса перестаёт быть стабильным идентификатором: заказ `1042` доступен по двум адресам. Сохранённые
  клиентом ссылки привязаны к версии.
- Версия меняется крупными шагами. Если ломающие изменения идут часто и по одному ресурсу, пути `v7`, `v8` быстро
  обесцениваются — тогда смотрят на [заголовок](../header-versioning/index.md) или версии по датам.
- Клиент не может перевести на новую версию один запрос, не меняя базовый URL для него.

## Когда брать

Публичный API с внешними интеграторами, редкие мажорные версии, инфраструктура, которой удобно различать версии по
пути. Для внутреннего API между сервисами одной команды версия в пути обычно избыточна: стороны выкатываются
согласованно, а совместимость держат правилом «только добавлять».

## См. также

- [API Versioning](../index.md), [Header versioning](../header-versioning/index.md),
  [Content negotiation](../content-negotiation/index.md)
- [REST](../../../rest/index.md)

## Источники

- [Laravel 13.x: Routing — Route Groups](https://laravel.com/docs/13.x/routing#route-groups)
