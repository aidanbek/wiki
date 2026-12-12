# Profiling

Измерение, где программа тратит ресурсы — чтобы оптимизировать по факту, а не по догадкам.

## Виды

- [**CPU profiling**](cpu-profiling/index.md) — где уходит процессорное время.
- [**Memory profiling**](memory-profiling/index.md) — паттерны выделения и удержания памяти.
- [**Flame graphs**](flame-graphs/index.md) — визуализация данных профайлера.

На практике: [pprof и `go tool trace` в Go](../../../languages/go/testing-and-profiling/index.md) — как снять и
прочитать CPU-, heap- и goroutine-профиль.
