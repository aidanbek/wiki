# OS Hardening

Меньше запущено — меньше атакуют. Для узлов Kubernetes и серверов баз список короткий, остальное даёт
[защита контейнеров](../container-security/index.md).

## Что посмотреть первым

```bash
ss -tulpn
systemctl list-unit-files --state=enabled
awk -F: '$3 == 0' /etc/passwd
systemd-analyze security
```

Слушающие порты, включённые службы, учётные записи с правами root, оценка изоляции служб. Каждую строку либо объясняют,
либо выключают.

## SSH

```text
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
AllowGroups ssh-users
```

- Проверка перед перезапуском — `sshd -t`; действующие значения — `sshd -T`. Текущую сессию не закрывают, пока не
  открылась новая.
- Файлы в `sshd_config.d` могут перекрыть основной: действует **первое** найденное значение.
- Ключи с сертификатами и сроком лучше бессрочных `authorized_keys`, которые никто не чистит.
- Порт SSH закрыт из интернета, вход через bastion или VPN. Смена порта убирает шум в логах, но не защищает.

## Ядро

```ini
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
kernel.yama.ptrace_scope = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
```

На узлах Kubernetes `rp_filter` и пересылку пакетов сверяют с требованиями сетевого плагина. Строгие значения с
некоторыми плагинами теряют трафик.

## Службы systemd

Свою службу изолируют в юните:

```ini
[Service]
User=app
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=/var/lib/app
CapabilityBoundingSet=
```

## Обновления и журнал

- Обновления безопасности ставятся автоматически, перезагрузка — по расписанию и по одному узлу. Новое ядро без
  перезагрузки не работает.
- Журналы уходят на другой сервер сразу: на взломанном узле их сотрут.
- `auditd` следит за входами, `sudo` и изменением `/etc`. Правил немного, иначе их никто не читает.

## Базовые наборы

CIS Benchmarks и STIG — готовые списки; OpenSCAP и Lynis сверяют с ними систему. Применяют выборочно и через Ansible,
сначала на стенде: полный профиль ломает работающие службы. Лучше всего ОС, где настраивать почти нечего (Talos,
Bottlerocket): узел заменяют, а не чинят.

## Источники

- [CIS Benchmarks](https://www.cisecurity.org/cis-benchmarks)
- [systemd.exec: параметры изоляции](https://www.freedesktop.org/software/systemd/man/latest/systemd.exec.html)
