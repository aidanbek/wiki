# OWASP Top 10

Список десяти самых распространённых и опасных классов уязвимостей веб-приложений, обновляемый OWASP. Это не чек-лист
«всё покрыли — безопасны», а отправная точка и общий язык для приоритизации рисков.

## Категории (редакция 2025)

- **A01 Broken Access Control** — доступ к чужим данным/действиям (см. [access-control](../access-control/index.md),
  [authorization](../../web-development/web-security/authorization/index.md));
  сюда же вошёл [SSRF](../ssrf/index.md), в редакции 2021 бывший отдельной категорией A10.
- **A02 Security Misconfiguration** — дефолтные пароли, лишние сервисы, открытые админки.
- **A03 Software Supply Chain Failures** — компрометация зависимостей, сборки и доставки; расширяет A06 редакции 2021
  про устаревшие компоненты (см. [supply-chain](../supply-chain/index.md)).
- **A04 Cryptographic Failures** — слабое/отсутствующее шифрование чувствительных данных.
- **A05 Injection** — SQL/NoSQL/командные инъекции из недоверенного ввода (см.
  [SQL injection](../../web-development/web-security/sql-injection/index.md),
  [XSS](../../web-development/web-security/xss/index.md)).
- **A06 Insecure Design** — изъяны на уровне архитектуры (лечит [threat-modeling](../threat-modeling/index.md)).
- **A07 Authentication Failures** — слабая аутентификация, сессии (см.
  [authentication](../../web-development/web-security/authentication/index.md)).
- **A08 Software or Data Integrity Failures** — небезопасные обновления, десериализация.
- **A09 Security Logging & Alerting Failures** — атаку не видно из-за отсутствия логов/алертов.
- **A10 Mishandling of Exceptional Conditions** — новая: ошибки обработки нештатных ситуаций, fail open.

## Как использовать

- Брать как baseline для review и security-тестов, а не как полный охват угроз.
- Для конкретного контекста есть отдельные списки: API Security Top 10, Mobile, LLM Top 10.
