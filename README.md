<p align="center"><img src="docs/icon.png" alt="Tailbar icon" width="96"></p>

# Tailbar for macOS

[![Build](https://github.com/s1ttt/tailbar-macos/actions/workflows/build.yml/badge.svg)](https://github.com/s1ttt/tailbar-macos/actions/workflows/build.yml)
[![License: BSD-3-Clause](https://img.shields.io/badge/license-BSD--3--Clause-blue.svg)](LICENSE)

**An unofficial menu bar app for the Homebrew `tailscaled` daemon.**
Connect to a tailnet, browse devices, select an exit node, and see whether a
local INCY or Happ bootstrap proxy is available. Tailbar also keeps the
network working across sleep, network changes and VPN client restarts.
Built for Apple Silicon and macOS 15 or later.

> [!IMPORTANT]
> Tailbar is independent of Tailscale, INCY, and Happ. It does not ship
> a VPN engine, a VLESS/Trojan client, or Tailscale credentials. It controls a
> separately installed Homebrew `tailscaled` through
> `/var/run/tailscaled.socket`. The official Tailscale macOS app is a different
> client and is not controlled by this interface.

[Русская версия](docs/README.ru.md) · [Installation](docs/INSTALL.md) ·
[Networking and limitations](docs/NETWORKING.md) · [Changelog](CHANGELOG.md)

## What you get

- A compact menu bar glyph of nine dots: the lit dots form a small bridge
  when connected, add a top dot when an exit node carries your traffic (a
  ring if it does not answer), show a ring in the middle on a health warning,
  and build up dot by dot while connecting. All dots dim means disconnected.
- A three-column window with devices, search, exit
  nodes, account state, settings, and diagnostics.
- A colored **top-left dot** on the menu bar glyph: amber means the
  INCY/Happ app is running without a detected local proxy; green means a local
  TCP listener is available. The Dock icon has a permanent green identity dot.
- **Sleep and wake** (on by default): Tailscale is stopped before the Mac
  sleeps. After wake, Tailbar waits for Wi-Fi and INCY/Happ, then reconnects
  with the same exit node, so a lid close no longer breaks the network.
- **Network health and repair** (on by default): if Wi-Fi is up but the
  internet is not, Tailbar finds out why and fixes it the way you would by
  hand: stop Tailscale, restart Wi-Fi, restore Tailscale. Typical causes are a
  missing default route, a route into a dead tunnel, stale DNS, or a stuck
  exit node. **Reconnect Tailscale** and **Repair Network** are also in the
  menu.
- Automatic connection without a local proxy when none is detected. Tailbar's
  single embedded background helper runs `tailscaled` with a detected HTTP
  CONNECT proxy on `127.0.0.1:10808`, `:10809`, or `:10820` and falls back to no
  local proxy when those listeners disappear.
- The same helper includes the route/DNS watchdog for direct Wi-Fi/Ethernet,
  **INCY TUN + Tailscale exit node**, and **Happ TUN + exit node** setups. The
  installer places this **one** embedded root helper as a single LaunchDaemon
  (`app.tailbar.helperd`), which runs both supervised shell workers as child
  processes. One helper background item appears in
  **System Settings → General → Login Items & Extensions → Allow in Background**
  instead of the old two `.sh` document icons. This helper path is IPv4-only.

The top-left dot checks only a listener's TCP port. It does **not** verify
proxy auth, CONNECT behavior, internet access, DNS privacy, or the route to an
exit node.

## Quick start

### One-line install from GitHub Releases (recommended)

Install `Tailbar.app` (and Homebrew `tailscale` if missing):

```sh
curl -fsSL https://raw.githubusercontent.com/s1ttt/tailbar-macos/main/install-release.sh | bash
```

The installer embeds one helper inside `Tailbar.app` and installs it as the
single root LaunchDaemon `app.tailbar.helperd` (root-owned copy in
`/Library/PrivilegedHelperTools/app.tailbar.helper/`, requiring `sudo` during
install/upgrade). Legacy two-script LaunchDaemons are removed automatically.
There is no separate services download; `--with-services` is accepted as a
deprecated compatibility alias.

### Manual DMG / ZIP install

1. Install [Homebrew](https://brew.sh/) and `brew install tailscale`.
2. Use the one-line installer above (recommended) so `Tailbar.app` and its
   single root helper `app.tailbar.helperd` are installed together with `sudo`.
   If you download the DMG/ZIP manually, drag `Tailbar.app` to **Applications**
   and then run `install-release.sh` (or `./install.sh` from a source checkout)
   so the helper LaunchDaemon is installed too. The app UI alone cannot modify
   root routes or start root `tailscaled`.
3. Open **Tailbar**; **Settings → Background helper** / **Diagnostics** shows
   the helper state. Legacy two-script LaunchDaemons are removed by the
   installer automatically. Turn on the connection, complete Tailscale sign-in
   if prompted, and select an exit node if desired.

Upgrading from **Tailnet Bridge 0.5** (`TailscaleMenuBar.app`)? Remove the old
app and turn **Launch at login** on again; see
[Upgrading from 0.5](docs/INSTALL.md#upgrading-from-05-tailnet-bridge--tailscalemenubarapp).

The community binary is **ad-hoc signed, not Apple-notarized** unless the
release was built with a Developer ID identity. macOS may require the
[Open Anyway flow](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac).
The single root helper is installed as a regular LaunchDaemon
(`app.tailbar.helperd`) by the installer; it does not depend on
`SMAppService`/Developer ID signing. Check the published SHA-256 file before
opening the download. See the [full installation guide](docs/INSTALL.md) for
verification, source builds, helper status, and uninstall instructions.

## How the pieces fit

```mermaid
flowchart LR
    UI["Tailbar<br/>menu bar and window"] -->|local CLI + pinned socket| TS["Homebrew tailscaled"]
    UI -->|Helper status| Helper["single root LaunchDaemon: app.tailbar.helperd"]
    Helper -->|child: tailscaled-wrapper.sh| Wrapper["bootstrap supervisor"]
    Helper -->|child: tailscale-watchdog.sh| Watchdog["route / DNS watchdog"]
    Wrapper -->|starts with HTTP_PROXY if available| TS
    Client["INCY / Happ<br/>optional subscription client"] -->|local HTTP CONNECT listener| Wrapper
    TS -->|tailnet / exit node| Net["Your tailnet"]
    Watchdog -->|IPv4 /1 routes, scoped routes, DNS| Routes["macOS routing table"]
    TS --> Routes
    UI -.->|"sleep / repair: stop, then restore"| TS
    UI -.->|"repair: restart Wi-Fi"| WiFi["Wi-Fi"]
```

Tailbar reads status and runs Tailscale commands: the ones you choose, plus
stopping Tailscale before sleep and restoring it afterwards. When network
repair is on, it may also restart Wi-Fi. The UI never changes routes itself
and needs no administrator rights. The embedded `TailbarHelper` is the only
root background item: the installer copies it and both tested shell scripts
from the app bundle into `/Library/PrivilegedHelperTools/app.tailbar.helper/`
and starts the single `app.tailbar.helperd` LaunchDaemon. It appends their logs
to `/var/log/tailbar-tailscaled.log` and
`/var/log/tailbar-route-watchdog.log`, and stops them cleanly on
`SIGTERM`/unload. See its state in **Settings → Background helper** or
**Diagnostics** (enabled, installed but not running, not installed, or error). Closing the window keeps the interface in
the menu bar. **Quit** disconnects Tailscale (`tailscale down`) and exits
Tailbar; with `TAILBAR_FOLLOW_APP=1` (default in the installed helper plist), the
wrapper also stops `tailscaled` until Tailbar is opened again. Review helper
behavior in [Networking](docs/NETWORKING.md).

## Privacy and scope

This repository contains synthetic examples only. The release app does not
bundle subscriptions, auth keys, tailnet data, route dumps, or any part of
the official Tailscale app. It reads account and device details from
your local daemon to display them; Tailscale itself handles authentication and
network traffic. There is no project-specific analytics or telemetry endpoint.
The automatic network repair checks reachability with an HTTP request to
`captive.apple.com`, the URL macOS itself probes; turning that setting off
stops it.

The source is [BSD-3-Clause](LICENSE). Tailbar's code and artwork are its
own: the menu bar glyph and the Dock icon are drawn in code
(`TailbarGlyph`, `Resources/GenerateAppIcon.swift`), and the app neither
bundles nor reads any other app's images. See
[Third-party notices](THIRD_PARTY_NOTICES.md).

Tailscale is a trademark of Tailscale Inc. INCY and Happ belong to their
respective owners. Their names appear here only to say what Tailbar works
with. Tailbar is an independent project, not affiliated with, sponsored by,
or endorsed by any of them.

## Build and contribute

```sh
./build.sh
./Tailbar.app/Contents/MacOS/Tailbar --self-test
codesign --verify --deep --strict Tailbar.app
```

The build requires Xcode Command Line Tools on Apple Silicon macOS 15+. It
compiles the app and `TailbarHelper`, embeds both tested shell scripts and the
single LaunchDaemon plist under `Contents/Resources/Helper/`, and signs the
helper and app. Ad-hoc signing (`CODESIGN_IDENTITY=-`) is the default and is
sufficient; pass `CODESIGN_IDENTITY="Developer ID Application: ..."` if you
want a custom signature for distribution.

`./install.sh` rebuilds, backs up an existing app bundle, installs
`Tailbar.app` in `/Applications`, removes legacy LaunchDaemons/scripts if
present, and installs/starts the single root helper `app.tailbar.helperd` with
`sudo`; it never installs the old two shell LaunchDaemons. See
[Contributing](CONTRIBUTING.md) for privacy and test guidance.
