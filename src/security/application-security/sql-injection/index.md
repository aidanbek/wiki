# SQL Injection

Данные пользователя попадают в текст запроса и становятся кодом. Последствия — чтение чужих таблиц, изменение данных,
иногда выполнение команд на сервере.

Примеры проверены на Laravel 13.49 (декабрь 2026).

## Уязвимо и исправлено

```php
DB::table('offers')->whereRaw("title = '{$title}'")->get();
```

При `$title = "x' OR '1'='1"` запрос вернул все строки таблицы. С привязкой — ни одной:

```php
DB::table('offers')->whereRaw('title = ?', [$title])->get();
DB::table('offers')->where('title', $title)->get();
```

Привязанное значение передаётся отдельно от текста запроса и кодом стать не может. Экранировать вручную не нужно.

## Что привязать нельзя

Имена таблиц и колонок, направление сортировки и ключевые слова параметром не передаются. Для них — список
разрешённых:

```php
$column = match ($request->query('sort')) {
    'price' => 'offers.price',
    'created' => 'offers.created_at',
    default => 'offers.id',
};
$direction = $request->query('direction') === 'desc' ? 'desc' : 'asc';

$query->orderBy($column, $direction);
```

`orderBy()` в Laravel заключает имя колонки в кавычки, а неверное направление отклоняет исключением. Инъекции нет, но
без списка пользователь отсортирует по любой колонке, в том числе скрытой, и по порядку строк восстановит значения.

## Где искать в Laravel

| Место | Риск |
|---|---|
| `DB::raw`, `whereRaw`, `selectRaw`, `orderByRaw`, `havingRaw` со склейкой | Прямая инъекция |
| `DB::statement`, `DB::unprepared` | То же; `unprepared` привязок не имеет |
| `orderBy($request->sort)` | Утечка через порядок |
| `where($request->all())` | Клиент выбирает колонки фильтра |
| Динамический SQL в функциях PL/pgSQL | Нужны `format('%I', …)` и `USING` |

## LIKE

`%` и `_` в значении — не инъекция, но шаблон: поиск по `%` вернул все строки. Их экранируют:

```php
$query->where('title', 'like', addcslashes($term, '%_\\').'%');
```

## Другие слои

- **Права роли.** Приложение подключается ролью без `SUPERUSER` и владения таблицами:
  [least privilege](../../access-control/least-privilege/index.md).
- **[RLS](../../access-control/row-level-security/index.md)** ограничивает чтение через забытый фильтр. От полноценной
  инъекции не спасает: атакующий сам вызовет `set_config`.
- **Ошибки** базы не показывают клиенту: по их тексту извлекают данные.
- **Статанализ.** PHPStan с типом `literal-string` в сигнатуре ловит склейку до запуска.
- **WAF** — дополнительный фильтр, а не исправление.

## Не только SQL

Правило «данные отдельно от команды» общее: в Elasticsearch не склеивают JSON и не передают ввод в `query_string` и
скрипты; процессы запускают массивом аргументов (`new Process(['convert', $path])`), а не строкой для shell.

## Источники

- [OWASP: SQL Injection Prevention Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/SQL_Injection_Prevention_Cheat_Sheet.html)
- [Laravel: Query Builder, Raw Expressions](https://laravel.com/docs/13.x/queries#raw-expressions)
