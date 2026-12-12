# Connection Pooling

Переиспользование заранее открытых соединений с БД вместо создания/закрытия на каждый запрос. Установка соединения
дорогая (TCP, TLS, аутентификация, fork backend-процесса в Postgres).

## Зачем

- Амортизирует стоимость установки соединения, снижает latency.
- Ограничивает число одновременных соединений → защищает БД от исчерпания `max_connections`.

## Настройка пула

- Размер пула — баланс между конкурентностью и нагрузкой на БД (часто меньше, чем кажется: cores * k).
- Параметры: max/min size, idle timeout, max lifetime, очередь ожидания.

## Реализации и режимы

- PgBouncer (session/transaction/statement pooling), ProxySQL, HikariCP, пулы в фреймворках/ORM.
- Подводные камни: сессионные настройки и SQL-уровневые `PREPARE`/`EXECUTE` ломаются в transaction-pooling; слишком
  большой пул вредит БД.
- Протокольные prepared statements в transaction/statement pooling PgBouncer поддерживает с 1.21
  (`max_prepared_statements`; с 1.24 включено по умолчанию, 200), в более старых версиях они ломаются.
