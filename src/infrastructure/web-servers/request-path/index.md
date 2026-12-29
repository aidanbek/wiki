# Путь запроса: WAF → Traefik → nginx → PHP-FPM

Обычная цепочка для PHP в Kubernetes. Каждый узел может ответить сам, и по ответу нужно понять, кто это был.

```text
Клиент ─TLS─► WAF/CDN ─TLS─► Traefik ─HTTP─► под: nginx ─FastCGI─► PHP-FPM ─► PostgreSQL
              фильтр,        маршрут          статика,             код
              кэш, DDoS      к сервису        буферы
```

## Кто за что отвечает

| | WAF | Traefik | nginx | PHP-FPM |
|---|---|---|---|---|
| Сертификат | публичный | для WAF | — | — |
| Маршрут | домен | хост и путь → Service | файл или `index.php` | маршруты Laravel |
| Лимит запросов | грубый, по IP | по IP и маршруту | редко | по пользователю |
| Размер тела | свой предел | обычно без предела | `client_max_body_size` | `post_max_size`, `upload_max_filesize` |
| Сжатие | да | можно | можно | нет |

Одну задачу решают в одном месте. Лимит сразу на трёх узлах даёт отказы, которые никто не может объяснить.

nginx в поде нужен потому, что Traefik не говорит по FastCGI. С [Octane и FrankenPHP](../../../languages/php/laravel/octane/index.md)
приложение само принимает HTTP, и этого узла нет.

## Кто ответил ошибкой

| Код | WAF | Traefik | nginx | Приложение |
|---|---|---|---|---|
| 403 | сработало правило | middleware | запрещённый файл | политика доступа |
| 404 | — | нет подходящего маршрута | нет файла | нет записи или маршрута |
| 413 | свой предел | `buffering` | `client_max_body_size` | `post_max_size` |
| 502 | origin недоступен | под отказал в соединении | FPM упал или убил воркер | — |
| 503 | origin недоступен | у сервиса нет готовых подов | `limit_req` | режим обслуживания |
| 504 | origin молчит | вышел таймаут ответа | вышел `fastcgi_read_timeout` | — |

Различают по виду ответа и логам:

- `404 page not found` простым текстом — Traefik, HTML с подписью `nginx` — nginx, страница с логотипом — WAF.
- Идут по логам снаружи внутрь. Последний узел, где запрос **есть**, и ответил ошибкой.
- Обходят узлы по одному:

```bash
curl -sv https://shop.example.kz/api/orders
curl -sv --resolve shop.example.kz:443:203.0.113.10 https://shop.example.kz/api/orders
kubectl port-forward deploy/shop 8080:80
curl -sv -H 'Host: shop.example.kz' http://127.0.0.1:8080/api/orders
```

Первый запрос идёт через WAF, второй — сразу в Traefik (адрес ingress), последний — сразу в nginx пода.

## Один идентификатор на всю цепочку

nginx берёт пришедший `X-Request-ID`, а без него создаёт свой:

```nginx
map $http_x_request_id $req_id {
    default $http_x_request_id;
    ""      $request_id;
}

server {
    add_header X-Request-ID $req_id always;

    location = /index.php {
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME $realpath_root$fastcgi_script_name;
        fastcgi_param HTTP_X_REQUEST_ID $req_id;
        fastcgi_pass 127.0.0.1:9000;
    }
}
```

Приложение пишет его в [контекст лога](../../observability/logging/index.md) и передаёт дальше. Значение от клиента —
чужие данные: на внешней границе его заменяют или ограничивают длину и набор символов.

## Настройки, которые должны сойтись

- **Таймауты** растут изнутри наружу. Иначе внешний узел сдаётся раньше, а PHP продолжает работать:
  [таймауты по цепочке](../../resilience/timeout-strategies/index.md#Таймауты-по-цепочке).
- **Размер тела**: `upload_max_filesize` < `post_max_size` ≤ `client_max_body_size` ≤ предел WAF.
- **Адрес клиента**: каждый узел доверяет только предыдущему —
  [доверенные прокси](../../../web-development/http/headers-and-cookies/index.md).
- **Keep-alive**: внутренний узел держит свободное соединение дольше внешнего, иначе редкие 502.
- **Остановка пода**: nginx и FPM завершаются по-разному, порядок —
  [жизненный цикл пода](../../containerization/k8s/pod-lifecycle/index.md).

## WAF не должен обходиться

Если Traefik доступен всему интернету, его адрес найдут по истории DNS или сертификатам и пойдут мимо фильтра.

1. Файрвол перед Traefik принимает 443 только с адресов WAF.
2. Надёжнее — [mTLS](../../../security/mtls/index.md) между WAF и origin: список адресов у облачного WAF общий для всех его
   клиентов.
3. Проверка: запрос с `--resolve` из посторонней сети должен не пройти.

Ложные срабатывания неизбежны: описание товара со словом `select` или HTML в редакторе. Новое правило сначала включают в
режиме наблюдения, исключение делают для конкретного пути и правила. Ответ WAF не доходит до логов приложения, поэтому рост
403 смотрят в панели WAF.

## Проверка примеров

Конфиг с `X-Request-ID` запущен на nginx 1.29.8 и PHP-FPM 8.5. Коды nginx получены в опыте на
[его странице](../nginx/index.md). Коды Traefik и WAF — по памяти, команды `kubectl` не запускались.

## См. также

- [Traefik](../traefik/index.md), [Kubernetes networking](../../containerization/k8s/networking/index.md).
- [TLS](../../../security/certificates/tls-ssl/index.md) — где завершается шифрование.
