# Threat Modeling

Систематический поиск потенциальных угроз ещё на этапе проектирования. Дешевле найти проблему в дизайне, чем чинить её
в production после взлома.

## Методологии

- STRIDE — Spoofing, Tampering, Repudiation, Info Disclosure, DoS, Elevation of Privilege.
- PASTA — альтернативная методология; LINDDUN — для угроз приватности.
- DREAD — шкала оценки риска, а не методология; Microsoft от неё отказалась из-за субъективности оценок.

## Процесс

- Decompose — разложить систему (data flow diagrams).
- Identify threats → assess risk → define mitigations.

## Артефакты и поддержание

- Документы: threat model diagrams, risk register.
- Обновляется при архитектурных изменениях.
- Вовлекает и security, и engineering команды — взгляд с двух сторон.
