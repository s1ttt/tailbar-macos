<p align="center">
  <img src="icon.png" alt="Tailbar" width="92">
</p>

<h1 align="center">Tailbar для macOS</h1>

<p align="center">
  <strong>Нативное менюбар-приложение для Homebrew Tailscale со встроенным Xray-core TUN клиентом.</strong>
</p>

<p align="center">
  <a href="https://github.com/s1ttt/tailbar-macos/releases/latest"><img src="https://img.shields.io/github/v/release/s1ttt/tailbar-macos?color=0a84ff&label=release" alt="Последний релиз"></a>
  <a href="https://github.com/s1ttt/tailbar-macos/actions/workflows/build.yml"><img src="https://github.com/s1ttt/tailbar-macos/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B%20Apple%20Silicon-informational" alt="macOS 15+ Apple Silicon">
  <a href="../LICENSE"><img src="https://img.shields.io/badge/license-BSD--3--Clause-blue.svg" alt="BSD-3-Clause"></a>
</p>

<p align="center">
  <a href="../README.md">English</a> ·
  <a href="INSTALL.md">Установка</a> ·
  <a href="XRAY.md">Архитектура Xray</a> ·
  <a href="NETWORKING.md">Сеть и ограничения</a> ·
  <a href="../CHANGELOG.md">История изменений</a>
</p>

---

## Быстрая установка

Требуется **Apple Silicon**, **macOS 15+** и Homebrew `tailscale` (установится автоматически, если его нет):

```sh
curl -fsSL https://raw.githubusercontent.com/s1ttt/tailbar-macos/main/install-release.sh | bash
```

Устанавливает `Tailbar.app` и единый системный хелпер (`app.tailbar.helperd`). Дальнейшие версии обновляются в один клик из **Settings → Updates** — без Терминала и пароля.

> [!NOTE]
> Сборки подписаны ad-hoc (без нотаризации Apple). Подробности по проверке SHA-256, установке из DMG и удалению — в [INSTALL.md](INSTALL.md).

---

## Возможности

### Центр управления в менюбаре
- **Два быстрых тумблера** — **Tailbar** (Tailscale) и **Xray** прямо в шапке меню, в компактных нативных пропорциях macOS.
- **Подменю `Xray >`:** **Избранные** серверы в один клик, отдельные подменю по подпискам (`Update` / `Ping Subscription`), **Ping Current / Favorites / All**, **Update All Subscriptions**, **Import from Clipboard**, а также быстрые галочки **Auto-connect** и **Send HWID**.
- **Работа в полноэкранных Space:** пока окно открыто на текущем рабочем столе, Tailbar работает как полноценное `.regular`-приложение с точкой в Dock; при закрытых окнах или переходе в полноэкранный Space автоматически переключается в `.accessory`.

### Встроенный Xray-core (`v26.11.9`)
- **Протоколы и транспорты:** VLESS (REALITY и Vision), VMess, Trojan, Shadowsocks, Hysteria2, SOCKS5, HTTP; TCP, WebSocket, gRPC, HTTPUpgrade, XHTTP; встроенные `geoip.dat` и `geosite.dat`.
- **Спокойный десктопный UI:** карточки подписок с трафиком и сроком действия, секция **Favorites** сверху, кликабельный **Proxy-GET пинг** на каждой строке, двойной клик для подключения и нативное контекстное меню по правому клику (`Connect`, `Ping`, `Favorite`, `Copy Link / Endpoint / JSON`, `Remove`).
- **Fail-closed защита TUN:** якорь `pf` (`com.apple/tailbar-xray-failclosed`) блокирует прямой выход трафика мимо Xray во время работы, запуска или перезапуска.
- **Опциональный HWID:** выключен по умолчанию; включается в **Settings → Xray** для панелей с лимитом устройств.

### Tailscale и стабильность сети
- **Устройства и Exit Node:** трёхколоночное окно с поиском, деталями устройств, копированием MagicDNS и переключением exit node в один клик.
- **Сон и пробуждение:** останавливает Tailscale перед сном и восстанавливает соединение с прежним exit node после пробуждения; быстрая проверка здоровья после короткого сна сама переподключает зависший exit node, даже если DISCO ping ещё отвечает.
- **Защита маршрутов и LAN:** восстанавливает локальный LAN-маршрут при выходе, автоматически делит конфликтующие подсети Tailscale (например, совпадающую `192.168.1.0/24`) через `/25` с закреплением локального шлюза и предупреждает об устаревшем хелпере после ручной установки из DMG.

---

## Режимы трафика

| Режим | Обычный интернет | Tailnet и хоумлаба | Локальная сеть (`en0`) |
|---|---|---|---|
| **Только Xray** (`Tailbar` Выкл, `Xray` Вкл) | Через **Xray TUN** (`pf` fail-closed) | Выкл | Напрямую |
| **Только Tailscale** (`Tailbar` Вкл, `Xray` Выкл) | Напрямую *(или через Exit Node)* | Через **Tailscale** | Напрямую |
| **Xray + Tailscale** (без Exit Node) | Через **Xray TUN** | Через **Tailscale** *(поверх Xray)* | Напрямую |
| **Xray + Tailscale + Exit Node** | `Mac → Xray → Tailscale → Exit Node` | Через **Tailscale** *(поверх Xray)* | Напрямую |

---

## Индикация иконки в менюбаре

| Состояние | Вид иконки |
|---|---|
| Отключено | Все 9 точек тусклые |
| Подключение / переключение | 16-кадровая бинарная анимация точек |
| Tailscale подключён | Классическая **T**-сетка (средний ряд + нижний центр) |
| Активен Exit Node | **T**-сетка + скруглённая стрелка `→` справа снизу |
| Предупреждение сети | **T**-сетка + значок `!` справа снизу |
| Статус встроенного Xray | Верхняя левая цветная точка: **зелёная** — работает · **оранжевая** — запуск · **красная** — ошибка |

---

## Архитектура

```mermaid
flowchart LR
    UI["Tailbar.app<br/>Менюбар и окно"] -->|Unix socket IPC| Helper["app.tailbar.helperd<br/>Единый Root LaunchDaemon"]
    UI -->|CLI / локальный сокет| TS["Homebrew tailscaled"]
    Helper -->|прямой запуск| TS
    Helper -->|xray run| Xray["Xray-core v26.11.9<br/>TUN + pf fail-closed"]
    Helper -->|route & DNS watchdog| Routes["Маршруты macOS и pf"]
    TS -->|подложка через Xray| Xray
    TS -->|tailnet / exit node| Tailnet["Ваш Tailnet"]
    Xray --> Internet["Интернет"]
```

Интерфейс работает без прав root. Один встроенный `LaunchDaemon` (`app.tailbar.helperd` в `/Library/PrivilegedHelperTools/app.tailbar.helper/`) управляет `tailscaled`, watchdog-ом маршрутов, Xray-core и транзакционными обновлениями приложения.

---

## Сборка из исходников

Требуется Xcode Command Line Tools на Apple Silicon macOS 15+:

```sh
./build.sh
./Tailbar.app/Contents/MacOS/Tailbar --self-test
./scripts/test-watchdog-routing.sh
codesign --verify --deep --strict Tailbar.app
```

Локальная установка из исходников: `./install.sh`. Автотесты включают **757 проверок приложения/Xray/апдейтера** и **124 теста маршрутизации watchdog** без изменения реальных маршрутов, DNS и `pf`. См. [CONTRIBUTING.md](../CONTRIBUTING.md).

---

## Приватность и лицензия

- **Только локально:** никакой телеметрии, аналитики или встроенных ключей. Профили и ссылки подписок хранятся локально и никогда не пишутся в логи.
- **Лицензия:** [BSD-3-Clause](../LICENSE). Включает оригинальный бинарник Xray-core v26.11.9 (MPL-2.0) — см. [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).
- Tailbar — независимый проект, не связанный с Tailscale Inc. и XTLS/Xray-core.
