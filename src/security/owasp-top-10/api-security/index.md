# OWASP API Security Top 10

Отдельный список для API. Половина его — про авторизацию: у API нет интерфейса, который скрыл бы лишнее, и клиент
напрямую передаёт идентификаторы и поля. Для бэкенда он полезнее [общего Top 10](../index.md).

Действует редакция 2023; более новой на странице проекта в декабре 2026 нет.

## Категории

| Код | Название | Пример в маркетплейсе | Где раскрыто |
|---|---|---|---|
| API1 | Broken Object Level Authorization | Чужой заказ по номеру | [Authorization](../../application-security/authorization/index.md) |
| API2 | Broken Authentication | Перебор кода из SMS | [Authentication](../../application-security/authentication/index.md) |
| API3 | Broken Object Property Level Authorization | В ответе видна закупочная цена | [Authorization](../../application-security/authorization/index.md) |
| API4 | Unrestricted Resource Consumption | `per_page=100000`, накрутка SMS | [OTP](../../application-security/authentication/otp/index.md) |
| API5 | Broken Function Level Authorization | Продавец вызывает метод администратора | [RBAC](../../access-control/rbac/index.md) |
| API6 | Unrestricted Access to Sensitive Business Flows | Бот выкупает акцию | Лимиты на бизнес-операцию |
| API7 | Server Side Request Forgery | Импорт по ссылке на внутренний адрес | [SSRF](../../application-security/ssrf/index.md) |
| API8 | Security Misconfiguration | `APP_DEBUG=true`, открытый Telescope | [CORS](../../application-security/cors/index.md) |
| API9 | Improper Inventory Management | Забытая `/api/v1` без проверок | [Versioning](../../../web-development/api-design/versioning/index.md) |
| API10 | Unsafe Consumption of APIs | Доверие ответу партнёра | Валидация как у ввода |

API1 — это чужой объект, API3 — чужое поле в своём объекте, API5 — чужая функция.

## Вопросы для ревью эндпоинта

1. Кто может вызвать и где это проверяется?
2. Принадлежит ли объект пользователю — для пути, тела и массивов?
3. Какие поля приходят и уходят, заданы ли они явно?
4. Чем ограничены размер страницы, тела, частота и стоимость?
5. Что будет, если вызвать десять тысяч раз или параллельно?
6. Обращается ли метод по адресу из запроса?
7. Что попадёт в лог и в текст ошибки?

## ASVS

Top 10 называет риски, а OWASP ASVS — список проверяемых требований. Актуальная версия — 5.0.0 (май 2025), три
уровня: первый — минимум для любого приложения, второй — для большинства систем с персональными данными и деньгами,
третий — для критичных.

ASVS берут как основу своего чек-листа: выбирают уровень, вычёркивают неприменимое, остальное распределяют между
ревью, тестами и CI. Проходить его целиком на каждом MR незачем.

## Источники

- [OWASP API Security Top 10 2023](https://owasp.org/API-Security/editions/2023/en/0x11-t10/)
- [OWASP ASVS](https://github.com/OWASP/ASVS)
