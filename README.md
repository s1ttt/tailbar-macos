<p align="center">
  <img src="docs/icon.png" alt="Tailbar" width="92">
</p>

<h1 align="center">Tailbar for macOS</h1>

<p align="center">
  <strong>Native macOS menu bar app for Homebrew Tailscale with a built-in Xray-core TUN client.</strong>
</p>

<p align="center">
  <a href="https://github.com/s1ttt/tailbar-macos/releases/latest"><img src="https://img.shields.io/github/v/release/s1ttt/tailbar-macos?color=0a84ff&label=release" alt="Latest release"></a>
  <a href="https://github.com/s1ttt/tailbar-macos/actions/workflows/build.yml"><img src="https://github.com/s1ttt/tailbar-macos/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B%20Apple%20Silicon-informational" alt="macOS 15+ Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-BSD--3--Clause-blue.svg" alt="BSD-3-Clause"></a>
</p>

<p align="center">
  <a href="docs/README.ru.md">Русская версия</a> ·
  <a href="docs/INSTALL.md">Installation</a> ·
  <a href="docs/XRAY.md">Xray Architecture</a> ·
  <a href="docs/NETWORKING.md">Networking</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

---

## Quick Install

Requires **Apple Silicon**, **macOS 15+**, and Homebrew `tailscale` (installed automatically if missing):

```sh
curl -fsSL https://raw.githubusercontent.com/s1ttt/tailbar-macos/main/install-release.sh | bash
```

Installs `Tailbar.app` and its single root helper (`app.tailbar.helperd`). Future releases update in one click from **Settings → Updates** — no Terminal or password prompt required.

> [!NOTE]
> Community releases are ad-hoc signed (not Apple-notarized). See [Installation](docs/INSTALL.md) for SHA-256 verification, DMG install, and uninstall steps.

---

## Features

### Menu Bar Control Center
- **Dual quick toggles** for **Tailbar** (Tailscale) and **Xray** right at the top of the menu bar dropdown, sized to match native macOS controls.
- **`Xray >` submenu** with 1-click **Favorites**, per-subscription submenus (`Update` / `Ping Subscription`), **Ping Current / Favorites / All**, **Update All Subscriptions**, **Import from Clipboard**, and inline **Auto-connect** / **Send HWID** toggles.
- **Full-screen Space friendly:** active-space-aware activation policy keeps Tailbar a full `.regular` app with a Dock dot on your Desktop and switches cleanly to `.accessory` over full-screen Spaces.

### Built-in Xray-core (`v26.11.9`)
- **Protocols & transports:** VLESS (REALITY & Vision), VMess, Trojan, Shadowsocks, Hysteria2, SOCKS5, HTTP; TCP, WebSocket, gRPC, HTTPUpgrade, XHTTP; bundled `geoip.dat` & `geosite.dat`.
- **Calm desktop UI:** grouped subscription cards with traffic/expiry metadata, **Favorites** section at the top, clickable per-row **Proxy-GET ping**, double-click to connect, and a native right-click context menu (`Connect`, `Ping`, `Favorite`, `Copy Link / Endpoint / JSON`, `Remove`).
- **Fail-closed TUN guard:** `pf` anchor (`com.apple/tailbar-xray-failclosed`) blocks direct physical egress while Xray is enabled, including during startup or restart.
- **Optional HWID headers:** off by default; opt in under **Settings → Xray** for panels with device limits.

### Tailscale & Network Reliability
- **Devices & Exit Nodes:** three-column native window with search, device details, MagicDNS copy, and 1-click exit node switching.
- **Sleep & wake recovery:** disconnects Tailscale before sleep and reconnects with the same exit node after wake; fast post-wake health checks catch wedged exit nodes even when DISCO ping still answers.
- **Route & LAN protection:** restores physical LAN routes on quit, automatically splits colliding Tailscale subnet routes (e.g. overlapping `192.168.1.0/24`) while keeping the local gateway pinned, and flags an outdated helper after manual DMG installs.

---

## Traffic Modes

| Mode | Regular Internet | Tailnet & Homelab | Local LAN (`en0`) |
|---|---|---|---|
| **Xray only** (`Tailbar` Off, `Xray` On) | Through **Xray TUN** (`pf` fail-closed) | Off | Direct |
| **Tailscale only** (`Tailbar` On, `Xray` Off) | Direct *(or via Exit Node)* | Through **Tailscale** | Direct |
| **Xray + Tailscale** (no Exit Node) | Through **Xray TUN** | Through **Tailscale** *(over Xray)* | Direct |
| **Xray + Tailscale + Exit Node** | `Mac → Xray → Tailscale → Exit Node` | Through **Tailscale** *(over Xray)* | Direct |

---

## Menu Bar Icon

| State | Visual |
|---|---|
| Disconnected | All 9 dots dim |
| Connecting / Switching | 16-frame crisp binary dot animation |
| Tailscale Connected | Classic **T** glyph (middle row + bottom center) |
| Exit Node Active | **T** glyph + rounded `→` arrow in bottom-right |
| Health Warning | **T** glyph + `!` badge in bottom-right |
| Built-in Xray Status | Top-left colored dot: **Green** running · **Orange** starting · **Red** failed |

---

## Architecture

```mermaid
flowchart LR
    UI["Tailbar.app<br/>Menu Bar & Dashboard"] -->|Unix socket IPC| Helper["app.tailbar.helperd<br/>Single Root LaunchDaemon"]
    UI -->|CLI / local socket| TS["Homebrew tailscaled"]
    Helper -->|direct supervisor| TS
    Helper -->|xray run| Xray["Xray-core v26.11.9<br/>TUN + pf fail-closed"]
    Helper -->|route & DNS watchdog| Routes["macOS Routes & pf"]
    TS -->|underlay via Xray when active| Xray
    TS -->|tailnet / exit node| Tailnet["Your Tailnet"]
    Xray --> Internet["Internet"]
```

The UI runs without root privileges. One embedded LaunchDaemon (`app.tailbar.helperd` in `/Library/PrivilegedHelperTools/app.tailbar.helper/`) supervises `tailscaled`, the route watchdog, Xray-core, and journaled in-app updates.

---

## Build from Source

Requires Xcode Command Line Tools on Apple Silicon macOS 15+:

```sh
./build.sh
./Tailbar.app/Contents/MacOS/Tailbar --self-test
./scripts/test-watchdog-routing.sh
codesign --verify --deep --strict Tailbar.app
```

Install locally from a checkout with `./install.sh`. Self-tests run **757 app/Xray/updater checks** and **124 watchdog routing tests** without touching live routes, DNS, or `pf`. See [CONTRIBUTING.md](CONTRIBUTING.md).

---

## Privacy & License

- **Local-only:** no analytics, no telemetry, no bundled credentials or subscriptions. Profiles and subscription URLs stay local and are never logged.
- **License:** [BSD-3-Clause](LICENSE). Embeds unmodified Xray-core v26.11.9 (MPL-2.0) — see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- Tailbar is an independent project, not affiliated with Tailscale Inc. or XTLS/Xray-core.
