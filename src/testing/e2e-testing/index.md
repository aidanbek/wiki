# E2E Testing

Сквозной тест проходит путь пользователя через развёрнутую систему: браузер, фронтенд, API, базы, очереди, соседние
сервисы. Это единственный уровень, который проверяет, что всё собрано вместе, — и самый дорогой: минуты вместо
миллисекунд, падения по причинам, не связанным с кодом, диагноз уровня «заказ не оформляется». Поэтому сквозных
тестов держат десятки, а не сотни, и только на критичные пути (см. [test strategies](../test-strategies/index.md)).

Примеры — Playwright для Python с pytest; в Playwright Test (TypeScript) те же понятия называются так же.

## Что покрывать

- Пути, на которых зарабатывает бизнес: поиск → карточка → корзина → оформление → оплата; регистрация и вход;
  загрузка прайса продавцом и появление оффера в поиске.
- По одному успешному сценарию на путь и один-два главных отказа (товар закончился, оплата отклонена).
- Не покрывать сквозными тестами валидацию полей, права доступа, варианты расчёта — это уровень feature и unit.

Сценарий без UI (цепочка вызовов API нескольких сервисов) — тоже сквозной тест; для него браузер не нужен,
достаточно HTTP-клиента.

## Локаторы и автоожидание

Локатор — описание того, как найти элемент, которое вычисляется заново при каждом действии. Перед действием
Playwright сам ждёт, пока элемент появится, станет видимым, стабильным и доступным; ассерты `expect` повторяются до
таймаута. Явные паузы не нужны.

| Локатор | Когда |
| --- | --- |
| `get_by_role("button", name="Оформить заказ")` | По умолчанию: так элемент видит пользователь и скринридер |
| `get_by_label`, `get_by_placeholder`, `get_by_text` | Поля форм, текстовые элементы |
| `get_by_test_id("cart-total")` | Нет устойчивой роли или текста; атрибут `data-testid` — договор с фронтендом |
| CSS и XPath | Крайний случай: привязка к вёрстке ломается первой |

```python
import re

from playwright.sync_api import Page, expect


def test_buyer_places_order(page: Page, seeded_offer) -> None:
    page.goto(f"/search?q={seeded_offer.article}")
    page.get_by_role("link", name=seeded_offer.title).click()
    page.get_by_role("button", name="В корзину").click()
    page.get_by_role("link", name="Корзина").click()

    expect(page.get_by_test_id("cart-total")).to_have_text("12 500 ₸")

    page.get_by_role("button", name="Оформить заказ").click()

    expect(page).to_have_url(re.compile(r"/orders/\d+"))
    expect(page.get_by_role("heading", name="Заказ оформлен")).to_be_visible()
```

Правила: никаких `time.sleep()` и `wait_for_timeout()`; ждать не время, а состояние (`expect(...)`, ответ на запрос
через `page.expect_response()`); проверять то, что видит пользователь, а не внутреннее состояние приложения.

## Изоляция через browser context

Browser context — отдельный профиль внутри одного процесса браузера: свои cookies, localStorage, кэш. Создаётся за
миллисекунды, поэтому каждый тест получает новый контекст (фикстуры `context` и `page` в pytest-playwright делают
это сами). Тесты не делят сессию, и их можно запускать параллельно. Два пользователя в одном сценарии (покупатель и
продавец) — два контекста в одном тесте.

Изоляция браузера не изолирует сервер: данные в базе стенда общие. Каждый тест создаёт свои сущности с уникальными
идентификаторами через API или фабрики стенда, не через UI, и не рассчитывает на то, что сосед оставил. Откат
транзакцией здесь не работает: приложение и тест — разные процессы (см.
[integration testing](../integration-testing/index.md)).

## Авторизация через `storageState`

Вход через форму в каждом тесте — лишние секунды и лишняя точка отказа. Вход выполняют один раз, сохраняют
состояние контекста в файл и подставляют его в новые контексты.

```python
import pytest
from playwright.sync_api import Browser

STATE = ".auth/buyer.json"


@pytest.fixture(scope="session", autouse=True)
def buyer_state(browser: Browser, base_url: str) -> None:
    context = browser.new_context(base_url=base_url)
    page = context.new_page()
    page.goto("/login")
    page.get_by_label("Телефон").fill("+77010000001")
    page.get_by_label("Код").fill("0000")
    page.get_by_role("button", name="Войти").click()
    page.wait_for_url("**/profile")
    context.storage_state(path=STATE)
    context.close()


@pytest.fixture(scope="session")
def browser_context_args(browser_context_args: dict, buyer_state: None) -> dict:
    return {**browser_context_args, "storage_state": STATE}
```

Файл состояния содержит токены и в репозиторий не попадает. Для параллельных воркеров, которые меняют данные
пользователя, заводят по учётной записи на воркер. Сам сценарий входа покрывает один отдельный тест с чистым
контекстом.

## Page Object Model

Page object прячет локаторы и шаги страницы за методами на языке пользователя. Тест читается как сценарий, а смена
вёрстки правится в одном месте.

```python
import re

from playwright.sync_api import Page, expect


class CartPage:
    def __init__(self, page: Page) -> None:
        self.page = page
        self.total = page.get_by_test_id("cart-total")
        self.checkout_button = page.get_by_role("button", name="Оформить заказ")

    def open(self) -> "CartPage":
        self.page.goto("/cart")
        return self

    def set_quantity(self, title: str, quantity: int) -> None:
        row = self.page.get_by_role("listitem").filter(has_text=title)
        row.get_by_label("Количество").fill(str(quantity))

    def checkout(self) -> None:
        self.checkout_button.click()
        expect(self.page).to_have_url(re.compile(r"/orders/\d+"))
```

- В page object — действия и локаторы; проверки сценария остаются в тесте.
- Объект на страницу или на крупный компонент (шапка, корзина), а не один «бог-объект» на сайт.
- Методы возвращают следующий page object, когда действие ведёт на другую страницу.

## Trace viewer

Трасса — архив с записью прогона: снимки DOM до и после каждого действия, сетевые запросы, консоль, исходный код
теста по шагам. Падение в CI разбирают по трассе, а не воспроизводят локально.

```shell
pytest --tracing retain-on-failure --video retain-on-failure --output test-results
playwright show-trace test-results/test-buyer-places-order/trace.zip
```

Трассы и видео складывают в артефакты джоба. Запись на каждый тест замедляет прогон, поэтому режим — «сохранять при
падении» (в Playwright Test — `trace: 'on-first-retry'`). У артефактов стоит `when: always`: отчёт JUnit нужен и от
упавшего джоба, а трассы успешных тестов в каталог не попадают. Тег образа должен совпадать с версией пакета
`playwright` в `requirements.txt`.

## Параллельность, шардинг, ретраи

- **Параллельность.** В pytest — `pytest-xdist` (`pytest -n 4`); в Playwright Test — воркеры по умолчанию.
- **Шардинг.** Набор делят между несколькими джобами CI. Playwright Test: `npx playwright test --shard=1/4`; с
  `fullyParallel: true` деление идёт по тестам, без него — по файлам, и шарды выходят неравными. Отчёты шардов
  собирают blob-репортёром и `npx playwright merge-reports`. В pytest ту же роль играет `parallel` в GitLab CI
  вместе с плагином разбиения набора.
- **Ретраи.** Повтор упавшего теста (`--reruns 2` с `pytest-rerunfailures`, `retries` в Playwright Test) допустим
  только в CI и только как страховка от сбоев стенда. Тест, прошедший с повтора, помечается как нестабильный и
  попадает в отчёт; рост их числа разбирают, а не гасят увеличением числа повторов (см.
  [flaky-тесты](../flaky-tests/index.md)).

```yaml
e2e:
  stage: verify
  image: mcr.microsoft.com/playwright/python:v1.66.0-noble
  parallel: 4
  script:
    - pip install -r requirements.txt
    - >
      pytest tests/e2e --base-url $STAGE_URL -n 2 --reruns 1
      --splits $CI_NODE_TOTAL --group $CI_NODE_INDEX
      --tracing retain-on-failure --junitxml report.xml
  artifacts:
    when: always
    paths:
      - test-results/
    reports:
      junit: report.xml
```

## Playwright, Cypress, Selenium

| | Playwright | Cypress | Selenium |
| --- | --- | --- | --- |
| Языки | TypeScript, JavaScript, Python, Java, .NET | JavaScript, TypeScript | Java, Python, C#, Ruby, JavaScript и другие |
| Браузеры | Chromium, Firefox, WebKit | Chromium-семейство, Firefox, WebKit экспериментально | Все, включая настоящий Safari |
| Архитектура | Управление браузером снаружи по протоколу | Тест выполняется внутри браузера | WebDriver, отдельный драйвер на браузер |
| Автоожидание | Встроено в действия и ассерты | Встроено, повтор команд | Нет, явные ожидания |
| Несколько вкладок, доменов, пользователей | Да, через контексты | Ограничено | Да |
| Параллельность и шардинг | Встроены и бесплатны | Параллельность по машинам — через платный облачный сервис или сторонние решения | Selenium Grid |
| Отладка | Trace viewer, codegen, UI mode | Интерактивный раннер с перемоткой шагов | Сторонние инструменты |

Критерии выбора: новый проект — Playwright; Cypress — когда тесты пишут фронтенд-разработчики и важен
интерактивный раннер, а сценарии не выходят за одну вкладку; Selenium — когда нужен язык или браузер, которых нет у
остальных, либо уже есть грид и большой набор.

## Типичные ошибки

- Сквозными тестами проверяют всё подряд; набор идёт час и красный через раз.
- `sleep` вместо ожидания состояния.
- Локаторы по CSS-классам и структуре вёрстки.
- Данные создаются через UI или берутся «какие есть на стенде».
- Тесты зависят друг от друга: второй использует заказ, созданный первым.
- Вход через форму в каждом тесте.
- Ретраи скрывают нестабильность, трассы не сохраняются.
- Стенд ходит в настоящие платёжные и SMS-сервисы.

## Чек-лист

- Список сквозных сценариев согласован с бизнесом и умещается на страницу.
- Локаторы — по роли, подписи или `data-testid`.
- Данные создаются тестом через API, уникальны, не требуют очистки для повторного запуска.
- Авторизация — через сохранённое состояние.
- Трассы при падении — в артефактах CI.
- Прогон укладывается в бюджет стадии; при росте — шардинг, а не отключение тестов.
- Нестабильные тесты уходят в карантин с владельцем.

## См. также

- [Test Strategies](../test-strategies/index.md), [Flaky-тесты](../flaky-tests/index.md),
  [Тестовые данные](../test-data/index.md), [Contract Testing](../contract-testing/index.md) — замена сквозным тестам
  между сервисами.
- [Тестирование в проде](../testing-in-production/index.md) — те же сценарии как синтетические проверки.

## Источники

- [Playwright: Locators](https://playwright.dev/python/docs/locators)
- [Playwright: Auto-waiting](https://playwright.dev/python/docs/actionability)
- [Playwright: Isolation](https://playwright.dev/python/docs/browser-contexts)
- [Playwright: Authentication](https://playwright.dev/python/docs/auth)
- [Playwright: Page object models](https://playwright.dev/python/docs/pom)
- [Playwright: Trace viewer](https://playwright.dev/python/docs/trace-viewer)
- [Playwright: Pytest plugin reference](https://playwright.dev/python/docs/test-runners)
- [Playwright Test: Sharding](https://playwright.dev/docs/test-sharding), [Retries](https://playwright.dev/docs/test-retries)
- [Cypress: Why Cypress](https://docs.cypress.io/app/get-started/why-cypress)
- [Selenium: WebDriver](https://www.selenium.dev/documentation/webdriver/)
