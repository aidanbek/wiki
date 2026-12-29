# High Cohesion

Содержимое класса относится к одному делу. Проверка: описать его одним предложением без «а также».

```php
final class ProductService
{
    public function __construct(
        private readonly Prices $prices,
        private readonly Images $images,
    ) {
    }

    public function discount(string $productId, int $percent): void
    {
        $this->prices->reduce($productId, $percent);
    }

    public function crop(string $productId, int $width): void
    {
        $this->images->crop($productId, $width);
    }
}
```

`discount()` не трогает `$images`, `crop()` не трогает `$prices`. Внутри два класса, объединённых словом «товар».

## Признаки низкой связности

- Методы делят поля на группы, которые не пересекаются.
- В имени `Manager`, `Helper`, `Common`, `Service` без уточнения.
- Тест одного метода создаёт зависимости, которые нужны только другим.

## Связь с SRP

Связность смотрит на код: работают ли методы вместе. [SRP](../../solid/single-responsibility/index.md) смотрит на людей:
кто просит изменить. Класс может быть связным и всё же отвечать перед двумя отделами.

## Перегиб

Одно действие, размазанное по шести классам по пять строк, тоже плохо связано: чтобы понять его, нужны все шесть.
Делить стоит то, что понимают и меняют отдельно.
