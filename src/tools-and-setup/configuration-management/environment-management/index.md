# Environment Management

Разделение конфигурации между окружениями (dev, staging, production). Ключевой принцип 12-factor: конфиг живёт в
переменных окружения, а не в коде — тогда один артефакт переносится между стадиями без пересборки.

## Что выносят в конфиг

- URL баз данных и внешних сервисов, API-ключи.
- Feature toggles, лимиты ресурсов, уровни логирования.
- Любое значение, отличающееся между dev/staging/prod.

## Инструменты

- `.env`-файлы (dotenv) для локальной разработки.
- Kubernetes ConfigMaps / Secrets для кластерных деплоев.
- Cloud parameter stores (AWS SSM/Secrets Manager, GCP Secret Manager) для прод-секретов.

## Подводные камни

- Config drift — настройки окружений расходятся со временем; держать единый источник истины.
- Управление секретами: не коммитить в репозиторий, шифровать, ротировать.
- Документировать обязательные переменные — иначе деплой падает на отсутствующем значении.

## См. также

- [Environments](../../environments/index.md) — сами стадии dev/staging/prod и их parity.
- [Configuration Management](../index.md) — обзор раздела: config servers, feature flags.
