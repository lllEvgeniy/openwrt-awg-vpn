# OpenWrt AmneziaWG Wi-Fi Split-Tunnel Setup

Этот набор нужен для автоматической настройки на роутере OpenWrt:

- `awg0` (AmneziaWG) как VPN-туннель
- отдельный Wi-Fi SSID для VPN-клиентов
- существующие сети LAN/Wi-Fi остаются без VPN (через WAN)
- policy based routing (PBR): только VPN-SSID идет в `awg0`
- kill switch для VPN-SSID: при падении `awg0` интернет у этой сети пропадает, а не уходит в WAN

## Состав

- `setup_awg_vpn_wifi.sh` — основной скрипт настройки

## Требования

- OpenWrt с установленным AmneziaWG (`proto amneziawg` должен поддерживаться)
- SSH-доступ к роутеру (`root`)
- файл конфига в формате AmneziaWG (пример ниже)
- интернет на роутере для установки `pbr`/`luci-app-pbr`

## Поддерживаемый формат конфига

Скрипт читает текстовый конфиг такого вида:

```ini
[Interface]
Address = 10.8.1.18/32
DNS = 1.1.1.1, 1.0.0.1
PrivateKey = <private_key>
Jc = 6
Jmin = 10
Jmax = 50
S1 = 117
S2 = 68
S3 = 53
S4 = 19
H1 = 1273269259-2003262218
H2 = 2081737705-2128819352
H3 = 2143085461-2144667760
H4 = 2146970410-2147377862
I1 = <r 2><b 0x...>
I2 =
I3 =
I4 =
I5 =

[Peer]
PublicKey = <public_key>
PresharedKey = <psk_optional>
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = 150.241.99.133:37222
PersistentKeepalive = 25
```

## Что делает скрипт

1. Парсит `[Interface]` и `[Peer]`.
2. Создает `network.awg0` с `proto=amneziawg`.
3. Записывает параметры Amnezia в правильные UCI-ключи `awg_*`.
4. Создает peer-секцию `amneziawg_awg0` и отключает `route_allowed_ips` (чтобы не увести весь трафик глобально).
5. Создает отдельную сеть `vpnlan` (`br-vpnlan`, по умолчанию `192.168.50.1/24`) и DHCP.
6. Создает отдельный SSID (запросит имя/пароль/radio).
7. Настраивает firewall:
   - зона `vpn` для `awg0`
   - зона `vpnlan` для отдельного SSID
   - forwarding только `vpnlan -> vpn`
   - удаляет `vpnlan -> wan` (kill switch)
   - гарантирует `lan -> wan`
8. Ставит и включает `pbr`:
   - `vpnlan -> awg0`
   - `lan -> wan`
9. Рестартует `network`, `dnsmasq`, `firewall`, `wifi`, `pbr`.

## Подготовка и запуск

### 1) Копирование на роутер

С локальной машины:

```bash
scp openwrt-awg-vpn/setup_awg_vpn_wifi.sh root@ROUTER_IP:/root/
scp amnezia.conf root@ROUTER_IP:/root/
```

### 2) Запуск на роутере

```sh
ssh root@ROUTER_IP
chmod +x /root/setup_awg_vpn_wifi.sh
/root/setup_awg_vpn_wifi.sh /root/amnezia.conf
```

Если путь к конфигу не передать аргументом, скрипт спросит его интерактивно.

### 3) Ответы на вопросы скрипта

Скрипт спросит:

- SSID для VPN-сети (по умолчанию `WiFiVPN`)
- пароль SSID (минимум 8 символов)
- radio (`radio1` по умолчанию)
- подсеть VPN Wi-Fi (по умолчанию `192.168.50.1/24`)
- подсеть обычной LAN для WAN-маршрута (по умолчанию `192.168.1.0/24`)

## Проверка результата

На роутере:

```sh
awg show
/etc/init.d/pbr status
uci show firewall | grep forwarding
```

Ожидаемо:

- есть `latest handshake` и растущий `transfer` в `awg show`
- `pbr` содержит policy для подсети `vpnlan` в `awg0`
- есть `lan -> wan`
- есть `vpnlan -> vpn`
- нет `vpnlan -> wan`

На клиентах:

- клиент обычного SSID: [https://ifconfig.io](https://ifconfig.io) показывает WAN IP
- клиент VPN SSID: [https://ifconfig.io](https://ifconfig.io) показывает VPN IP

## Проверка kill switch

1. Подключить устройство к VPN SSID.
2. Запустить пинг:

```bash
ping 1.1.1.1
```

3. На роутере:

```sh
ifdown awg0
```

Ожидание: у VPN SSID интернет полностью пропадает (пинг 100% loss).

4. Вернуть VPN:

```sh
ifup awg0
```

Интернет на VPN SSID возвращается через туннель.

## Важные замечания

- Перед запуском желательно сделать backup:

```sh
sysupgrade -b /tmp/openwrt-backup-$(date +%F).tar.gz
```

- Скрипт изменяет `network`, `wireless`, `dhcp`, `firewall`, `pbr`.
- Если запускать повторно, будет создан новый `wifi-iface` для VPN SSID.
- Скрипт использует WPA2 (`psk2`) для максимальной совместимости клиентов.
- Если роутер не поддерживает `amneziawg`, скрипт завершится ошибкой при поднятии интерфейса.

## Откат (базовый)

Если нужно быстро вернуть состояние:

1. Восстановить backup `sysupgrade -r /tmp/openwrt-backup-<date>.tar.gz`, либо
2. Удалить вручную созданные секции (`awg0`, `vpnlan`, `br_vpnlan`, VPN `wifi-iface`, `firewall.vpn*`, `pbr` policies) и перезапустить сервисы.

