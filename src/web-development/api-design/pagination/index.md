# Pagination

Отдача больших наборов данных порциями вместо всего сразу. Главный выбор — между удобством (прыжок на любую страницу) и
производительностью/консистентностью на больших объёмах.

## Подходы

- [Offset-based](offset-based/index.md) — `?offset=20&limit=10`; просто, но медленно на больших смещениях. Page-based
  (`?page=3&per_page=10`) — его вариант: те же минусы, но дружелюбные URL.
- [Cursor-based](cursor-based/index.md) — курсор на позицию; быстро и консистентно, но без прыжка на страницу N.

## Как выбрать

- Небольшие данные, админки → offset/page (нужен прыжок на страницу).
- Большие данные, ленты, infinite scroll → cursor (производительность и консистентность).

См. также: [фасеты и пагинация в Elasticsearch](../../../databases/nosql/search/elasticsearch/facets-and-pagination/index.md)
— предел `from + size`, `search_after` и point in time.
