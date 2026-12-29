# Time-Series Databases

Временной ряд — значение, время и набор меток: температура датчика, цена товара, число запросов. Пишут почти только новое,
читают диапазонами, старое теряет ценность.

## Хватит ли PostgreSQL

2 млн измерений от 1000 устройств за двое суток, PostgreSQL 17, дневные партиции:

| | Значение |
|---|---|
| Вставка одним запросом | 1,3 с |
| Таблица | 100 МБ |
| Индекс `(device, ts)` | 61 МБ |
| BRIN по времени | 48 КБ |
| Среднее по устройству за сутки, сырые данные | 1,9 мс |
| То же по часовой свёртке | 0,3 мс |

| Условие | Решение |
|---|---|
| До тысяч измерений в секунду, хранение — месяцы | партиции, индекс `(метка, ts)`, свёртка |
| То же, но свёртки и сжатие не хочется писать самим | [TimescaleDB](timescaledb/index.md) |
| Метрики серверов и приложений | [Prometheus](../../infrastructure/observability/metrics/prometheus/index.md) |
| Сотни тысяч в секунду, запросы по всем устройствам | [ClickHouse](../nosql/column-family/clickhouse/index.md) |
| Нужно соединять с заказами и товарами | PostgreSQL или TimescaleDB |

Числа в условиях — ориентир, проверяют на своих данных. Место кончается раньше скорости: 1000 измерений в секунду по 80 байт
с индексом — 7 ГБ в сутки. Специализированные базы сжимают это в разы, обычный PostgreSQL — нет.

## Свёртка

Сырые данные хранят недолго, почасовые — долго.

```sql
CREATE TABLE measurements_hour (
    hour timestamptz NOT NULL,
    device int NOT NULL,
    cnt bigint NOT NULL,
    sum double precision NOT NULL,
    min double precision NOT NULL,
    max double precision NOT NULL,
    PRIMARY KEY (device, hour)
);

INSERT INTO measurements_hour
SELECT date_trunc('hour', ts), device, count(*), sum(v), min(v), max(v)
FROM measurements
WHERE ts >= date_trunc('hour', now()) - interval '3 hours'
GROUP BY 1, 2
ON CONFLICT (device, hour) DO UPDATE
    SET cnt = excluded.cnt, sum = excluded.sum, min = excluded.min, max = excluded.max;
```

- Хранят `sum` и `cnt`, а не среднее: среднее из средних неверно, если в часах разное число измерений.
- Перцентили так не свернуть. Хранят гистограмму или сырые данные.
- Пересчёт нескольких последних часов подхватывает опоздавшие измерения, `ON CONFLICT` делает его повторяемым. Начало окна
  выравнивают по часу, иначе первый час посчитается наполовину и затрёт верное значение.
- Сырую партицию удаляют только после свёртки.

Пропуски видны, если соединить с полным рядом часов:

```sql
SELECT g.hour, m.cnt
FROM generate_series('2026-12-02 18:00+00'::timestamptz, '2026-12-02 23:00+00', '1 hour') AS g(hour)
LEFT JOIN measurements_hour m ON m.hour = g.hour AND m.device = 7
ORDER BY g.hour;
```

«Нет данных» и «ноль» — разные вещи: первое значит, что датчик молчит.

## Кардинальность

Каждый уникальный набор меток — отдельный ряд. В Prometheus и InfluxDB число рядов определяет расход памяти. Метка
`user_id` или `order_id` создаёт миллионы рядов и роняет сервер. Для событий с уникальными признаками нужны журнал или
ClickHouse.

## Проверка примеров

PostgreSQL 17, данные в памяти, один прогон. Другие базы для сравнения не запускались.

## См. также

- [Партиции](../scaling/partitioning/index.md) — создание и удаление по срокам.
- [Типы индексов: BRIN](../relational/postgres/index-types/index.md#brin).
- [InfluxDB](influxdb/index.md).
