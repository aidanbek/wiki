# Zero-Downtime Migrations

Изменение схемы без остановки приложения. Ключевая идея — каждый шаг обратно совместим, а код и схема меняются
независимо и постепенно.

## Expand-Contract (parallel change)

1. Expand: добавить новое (колонку/таблицу) обратно совместимо.
2. Migrate: бэкфилл данных + двойная запись в старое и новое.
3. Switch: переключить чтение/запись кода на новое.
4. Contract: удалить старое, когда оно больше не используется.

## Практики

- Только backward-compatible изменения в одном релизе; деструктив — отдельным поздним шагом.
- MySQL: online DDL (8.0) или внешние инструменты gh-ost/pt-osc, чтобы не блокировать таблицу.
- PostgreSQL: online DDL нет, большинство `ALTER TABLE` берут ACCESS EXCLUSIVE — держать блокировку коротко
  (`lock_timeout`), индексы создавать через `CREATE INDEX CONCURRENTLY`, ограничения — `NOT VALID` + `VALIDATE`.
- NOT NULL в PostgreSQL: nullable + backfill → `CHECK (col IS NOT NULL) NOT VALID` → `VALIDATE CONSTRAINT` →
  `SET NOT NULL` (с PG 12 без скана таблицы) → `DROP CONSTRAINT`.

## Координация с деплоем

- Миграция совместима и со старым, и с новым кодом во время раскатки (rolling/blue-green).

## См. также

- [PostgreSQL: блокировки](../../relational/postgres/locks/index.md) — очередь блокировок, матрица конфликтов
  и почему миграции нужен `lock_timeout`.
- [zero-downtime deployment](../../../infrastructure/deployment/strategies/zero-downtime/index.md) — выкладка кода
  без простоя.
