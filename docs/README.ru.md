# Tailbar для macOS

Приложение в менюбаре для Tailscale с **встроенным Xray-клиентом**.
Показывает устройства и состояние tailnet через отдельный Homebrew
`tailscaled`, позволяет подключаться и выбирать exit node, а также запускает
Xray-core как внешний TUN-туннель с подписками, списком серверов и ping через
прокси. Кроме того, Tailbar сохраняет работоспособность сети после сна Mac,
смены сети и перезапуска VPN-клиентов. Поддерживаются Apple Silicon и
macOS 15+.

Приложение не содержит движок Tailscale, подписки, прокси-данные или ключи.
Оно использует CLI и сокет `/var/run/tailscaled.socket` и встраивает
неизменённый бинарник Xray-core v26.11.9 (MPL-2.0) с лицензией и geodata.
Официальное приложение Tailscale — отдельный клиент; Tailbar им не управляет.
Проект не связан с Tailscale, XTLS/Xray-core, INCY или Happ.

[English version](../README.md) · [Установка](INSTALL.md) ·
[Архитектура Xray](XRAY.md) · [Сеть и ограничения](NETWORKING.md) ·
[Changelog](../CHANGELOG.md)

## Что входит

- **Значок в менюбаре** — девять точек: подключено — «мостик», включён exit
  node — верхняя точка (кольцо, если exit node не отвечает), предупреждение —
  кольцо в центре, при подключении точки собираются по одной, отключено — все
  тусклые.
- **Окно с тремя колонками:** устройства Tailscale, поиск, exit node,
  состояние аккаунта, раздел **Xray** (профили и подписки), настройки и
  диагностика.
- **Цветная верхняя левая точка:** янтарная — приложение INCY/Happ запущено
  без локального прокси; зелёная — локальный TCP-порт доступен. Открытый порт
  не доказывает, что прокси работает или что трафик идёт через exit node.
  Зелёная точка в **Dock** — постоянный идентификатор.
- **Встроенный Xray-core v26.11.9:** VLESS (включая REALITY и Vision), VMess,
  Trojan, Shadowsocks, Hysteria2, SOCKS5 и HTTP; транспорты TCP, WebSocket,
  gRPC, HTTPUpgrade и XHTTP; маршрутизация `geoip:`/`geosite:` с
  `geoip.dat`/`geosite.dat` рядом с бинарником. В режиме TUN Xray — внешний
  туннель (Tailscale поверх него или exit node внутри). SOCKS5/HTTP proxy
  inbound есть в конфигураторе, но отдельного режима системного прокси в UI
  пока нет.
- **Подписки и серверы:** несколько URL подписок (base64, список URI или Xray
  JSON), метаданные `subscription-userinfo` (трафик/срок), заголовки
  `Profile-Update-Interval` и `Profile-Title`, ручное и автообновление по
  интервалу. Импорт share-URI, Xray JSON, файлов `.json`/`.txt` и вставка из
  буфера; вставленный в поле импорта URL подписки создаёт подписку. Список
  серверов с поиском и сортировкой (имя, протокол, подписка, ping).
- **HWID:** тумблер **Send HWID** отправляет стабильный ID устройства как
  `X-HWID` и заголовки `X-Device-OS`, `X-Ver-OS`, `X-Device-Model` для панелей
  с лимитом устройств. После изменения обновите подписку.
- **Ping via Proxy GET:** каждый сервер проверяется через собственный временный
  outbound Xray двумя HTTP GET по keepalive-соединению, засчитывается лучший
  результат. URL теста и конкурентность настраиваются (по умолчанию 10
  серверов одновременно, 1–50); успех только HTTP 2xx, редиректы не
  выполняются. Пакет можно отменить.
- **Xray TUN + Tailscale:** публичный интернет идёт через Xray TUN, tailnet и
  MagicDNS остаются на Tailscale utun; exit node Tailscale работает внутри
  Xray TUN через scoped-маршруты без петли. Fail-closed pf anchor
  `com.apple/tailbar-xray-failclosed` блокирует прямой физический выход, пока
  Xray включён (кроме loopback, LAN/DHCP, системного DNS и адреса прокси), в
  том числе при старте, падении или перезапуске Xray. Маршруты, маркеры и DNS
  очищаются при остановке/выходе/пробуждении; watchdog устойчив к
  появлению/исчезновению Xray TUN.
- **Один root-helper и watchdog маршрутов/DNS:** установщик ставит единственный
  LaunchDaemon `app.tailbar.helperd` (вместо старых двух shell-демонов). Он
  запускает проверенные wrapper и watchdog как дочерние процессы и управляет
  Xray через root-owned Unix-сокет. В **System Settings → General → Login
  Items & Extensions → Allow in Background** появляется один фоновый элемент.
- **Обновление из приложения:** в **Settings → Tailbar updates** доступны
  **Check for updates**, **Update to vX.Y.Z** и **Release notes**. Встроенный
  root-helper скачивает официальный релиз с GitHub (ZIP до 200 МБ) вместе с
  `.sha256` (до 1 МБ), проверяет контрольную сумму, целостность
  `codesign --verify --deep --strict`, ожидаемые идентификаторы и plist,
  устанавливает `Tailbar.app` и все встроенные helper-файлы, перезапускает
  helper и приложение — без терминала, ручного unzip и запроса `sudo`.
  Установка журналируется: ошибки и прерванные фазы откатываются из бэкапов
  (ошибки отката показываются, бэкапы остаются для ручного восстановления).
  Предыдущее приложение сохраняется как
  `/Applications/Tailbar.app.backup-update-<timestamp>-<shortid>`; хранятся
  только два последних in-app бэкапа `backup-update-*`, бэкапы установщика
  (`Tailbar.app.backup-<timestamp>`) не трогаются. После запуска/обновления
  приложение подхватывает уже идущее обновление и повторяет Xray Auto-connect,
  когда helper снова доступен; ручное выключение сбрасывает этот повтор. Если
  содержимое LaunchDaemon plist изменилось, его применяет временная launchd-
  задача; если нет — используется обычный перезапуск helper. Перед
  перезапуском после обновления приложение закрывает sheet Settings/Diagnostics
  и attached sheet, затем отдельный watcher ждёт реального выхода старого PID
  (`kill -0` до 10 с с шагом 0.1 с; через 3 с — SIGTERM, через 5 с — SIGKILL)
  и только потом открывает новое приложение. На старте helper также
  восстанавливает зависший старый процесс, если `.installed` совпадает с
  текущим бандлом: завершает только stale-процесс (запущен до установки или из
  другого/backup-пути, не helper/xray/свои процессы) и открывает новое
  приложение в GUI-сессии console user через `launchctl asuser`, не дублируя
  уже запущенный экземпляр. Логика покрыта 540 self-тестами.
  **Важно о подписи:** проверка `codesign` в апдейтере — это целостность и
  ожидаемые идентификаторы, а не аутентификация издателя Apple. Для ad-hoc
  релизов доверие основано на закреплённом GitHub-репозитории
  (`s1ttt/tailbar-macos`) по HTTPS и SHA-256 из релиза; аутентификация издателя
  требует подписи Developer ID и нотариализации.
- **Сон и пробуждение Mac** (включено по умолчанию): перед сном выполняется
  `tailscale down`; после пробуждения Tailbar ждёт Wi-Fi/Ethernet, INCY/Happ и
  (если активен) Xray TUN, затем возвращает `tailscale up` с тем же exit node.
  Ручное подключение отменяет автоматическое. Тот же цикл — **Reconnect
  Tailscale** в меню и настройках.
- **Защита от «Wi-Fi есть, интернета нет»** (включено по умолчанию): проверяет
  маршруты, DNS, `captive.apple.com` и ping exit node; чинит остановкой
  Tailscale, перезапуском Wi-Fi и возвратом Tailscale (не более двух попыток).
  **Repair Network** запускает ремонт вручную. При активном Xray TUN Wi-Fi не
  перезапускается, сам TUN считается клиентским туннелем.
- Без локального прокси Tailbar подключает Tailscale напрямую; wrapper
  использует найденный HTTP CONNECT прокси на `127.0.0.1:10808`, `:10809`
  или `:10820` и возвращается к прямому режиму, когда порт пропадает.

**Ограничения v0.10.3:** TUIC не поддерживается; импорт Clash YAML и
sing-box JSON не поддерживается (только share-URI и Xray JSON); в UI Xray
работает в режиме TUN, системного прокси пока нет; для импортированных raw
Xray JSON конфигов ping работает только если удаётся извлечь один proxy-outbound.
Перенаправление exit-node для Xray и старый route-helper
IPv4-ориентированы; pf anchor опирается на стандартный wildcard
`anchor "com.apple/*"` в `/etc/pf.conf`. Подробности — в [XRAY.md](XRAY.md) и
[NETWORKING.md](NETWORKING.md).

## Быстрая установка

Нужны **Apple Silicon** и **macOS 15+**, а также Homebrew `tailscale`.

### В одну команду из GitHub Releases (рекомендуется)

Установка или обновление `Tailbar.app` (и Homebrew `tailscale`, если его нет).
Для единственного root-helper `app.tailbar.helperd` нужен **`sudo`** один раз;
в `/Library/PrivilegedHelperTools/app.tailbar.helper/` копируются
`TailbarHelper`, `xray`, geodata и два shell-скрипта. Старые два LaunchDaemon
удаляются автоматически. Флаг `--with-services` оставлен только для
совместимости. Настройки, состояние Tailscale, exit node и Xray-профили с
подписками при обновлении сохраняются. Начиная с v0.10.1 следующие обновления
можно ставить из **Settings → Tailbar updates** одной кнопкой (v0.10.2 усилил
апдейтер; v0.10.3 исправляет перезапуск после обновления — закрывает modal
sheet и ждёт выхода старого PID, а helper-side recovery автоматически завершает
обновление с v0.10.2).

```sh
curl -fsSL https://raw.githubusercontent.com/s1ttt/tailbar-macos/main/install-release.sh | bash
```

### Вручную через DMG / ZIP

1. Установите `brew install tailscale`.
2. Используйте установщик в одну команду выше (рекомендуется): он ставит
   `Tailbar.app` и единственный root-helper `app.tailbar.helperd` вместе.
   При ручной установке DMG/ZIP перетащите `Tailbar.app` в «Программы» и
   запустите `install-release.sh` (или `./install.sh` из исходников), чтобы
   установить helper. Само окно приложения не может менять root-маршруты и
   запускать root `tailscaled`.
3. Откройте приложение; статус helper — в **Settings → Background helper** и
   **Diagnostics**. Включите Tailscale, пройдите вход и при необходимости
   выберите exit node. Для Xray откройте раздел **Xray**, добавьте подписку
   или импортируйте URI/JSON и включите Xray.

Обновляетесь с **Tailnet Bridge 0.5** (`TailscaleMenuBar.app`)? Удалите
старое приложение и заново включите **Launch at login** — подробности в
разделе [Upgrading from 0.5](INSTALL.md#upgrading-from-05-tailnet-bridge--tailscalemenubarapp).

Бинарный пакет **подписан ad-hoc и не нотариализован Apple**, если релиз не
собран с Developer ID; ad-hoc-подпись подтверждает только целостность, а не
издателя. Для обновлений из приложения доверие опирается на закреплённый
GitHub-репозиторий по HTTPS и SHA-256 релиза; аутентификация издателя требует
Developer ID и нотариализации. Если macOS заблокирует запуск, используйте
[официальную процедуру Open Anyway](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac).
Единственный root-helper `app.tailbar.helperd` устанавливается обычным
LaunchDaemon и не требует `SMAppService`/Developer ID. Подробности проверки,
сборки из исходников, статуса helper и удаления — в [INSTALL.md](INSTALL.md).

## Что приложение делает с системой

Tailbar читает состояние и выполняет команды Tailscale: выбранные вами, а
также остановку перед сном и возврат после пробуждения. При включённом ремонте
сети оно может перезапустить Wi-Fi. Само UI-окно маршруты не меняет и прав
администратора не требует. Встроенный root-helper `app.tailbar.helperd`
управляет `tailscaled`, маршрутами/DNS и Xray; логи пишутся в
`/var/log/tailbar-tailscaled.log`, `/var/log/tailbar-route-watchdog.log` и
`/var/log/tailbar-xray.log`. **Quit** отключает Tailscale (`tailscale down`),
останавливает Xray и закрывает Tailbar; при `TAILBAR_FOLLOW_APP=1` (по
умолчанию) `tailscaled` также останавливается и запускается при следующем
открытии Tailbar.

## Конфиденциальность

В репозитории только синтетические примеры. Приложение не содержит
встроенных подписок, ключей, данных tailnet или официального Tailscale.
Добавленные вами Xray-профили, URL подписок и их секреты хранятся локально и
отправляются только на указанные вами адреса; URL и credentials не пишутся в
логи. HWID генерируется локально и отправляется только при включённом **Send
HWID**. Телеметрии проекта нет. Апдейтер обращается к GitHub Releases API и
файлам релиза только при проверке или установке обновления. Ремонт сети
обращается к `captive.apple.com`, ping — только к настроенному URL (по
умолчанию `https://www.gstatic.com/generate_204`).

## Лицензия и товарные знаки

Исходный код распространяется по [BSD-3-Clause](../LICENSE). Код и графика
Tailbar собственные: значок в менюбаре и иконка в Dock рисуются в коде,
чужих изображений приложение не содержит и не читает. Встроенный Xray-core
v26.11.9 распространяется по MPL-2.0; см. [Third-party notices](../THIRD_PARTY_NOTICES.md).
Tailscale — товарный знак Tailscale Inc.; INCY и Happ принадлежат своим
владельцам. Названия упоминаются только для указания совместимости. Проект не
связан с разработчиками Tailscale, INCY или Happ и не одобрен ими.
