<p align="center"><img src="docs/icon.png" alt="Tailbar icon" width="96"></p>

# Tailbar for macOS

[![Build](https://github.com/s1ttt/tailbar-macos/actions/workflows/build.yml/badge.svg)](https://github.com/s1ttt/tailbar-macos/actions/workflows/build.yml)
[![License: BSD-3-Clause](https://img.shields.io/badge/license-BSD--3--Clause-blue.svg)](LICENSE)

**A menu bar app for Tailscale and a built-in Xray client.**
Connect to a tailnet through the Homebrew `tailscaled` daemon, browse devices,
select an exit node, and now also run Xray-core as an outer TUN tunnel with
subscriptions, server management and proxy-verified ping. Tailbar also keeps
the network working across sleep, network changes and VPN client restarts.
Built for Apple Silicon and macOS 15 or later.

> [!IMPORTANT]
> Tailbar is independent of Tailscale, XTLS/Xray-core, INCY, and Happ. It
> controls a separately installed Homebrew `tailscaled` through
> `/var/run/tailscaled.socket` and embeds the unmodified Xray-core v26.11.9
> (MPL-2.0) binary with its license. It does not ship subscriptions, proxy
> credentials, or Tailscale credentials. The official Tailscale macOS app is a
> different client and is not controlled by this interface.

[Русская версия](docs/README.ru.md) · [Installation](docs/INSTALL.md) ·
[Xray architecture](docs/XRAY.md) · [Networking and limitations](docs/NETWORKING.md) ·
[Changelog](CHANGELOG.md)

## What you get

- A native-matched menu bar glyph: a classic `T` in a 3×3 dot matrix sized to
  match official Tailscale. An exit node adds a crisp rounded-stroke `→`
  arrow with a knockout halo; a health warning adds an exclamation badge; all
  connect and switch transitions play a 16-frame crisp binary connecting
  animation; all dots dim means disconnected.
- A three-column window with Tailscale devices, search, exit nodes, account
  state, **Xray** profiles/subscriptions, settings, diagnostics, and the
  Xray section. The **Xray** tab uses calm tinted selection with a crisp accent
  border, clickable per-row Ping, double-click connect/switch, a native
  right-click context menu (`Connect`, `Ping`, `Favorite`, `Copy Share Link`,
  `Copy Endpoint`, `Copy JSON Config`, `Remove`), grouped subscription cards
  with 2-line headers and Ping Favorites, and a focused details pane.
- A colored **top-left Xray status dot** on the menu bar glyph: green means
  Xray is running, orange means starting, red means failed, hidden when Xray is
  off. The Dock icon has a permanent green identity dot.
- **Menu bar Xray control center:** compact native-scale `Tailbar` and `Xray`
  toggle headers (`38×20 pt` switches, 34 pt height, full menu width) plus an
  `Xray >` submenu with direct Favorites, per-subscription `Update` / `Ping
  Subscription`, `Ping Current` / `Ping Favorites` / `Ping All`, `Update All
  Subscriptions`, `Import from Clipboard`, and inline `Auto-connect Xray` /
  `Send Device ID (HWID)` toggles. Long network warnings are truncated with the
  full text in the tooltip.
- **Sleep and wake** (on by default): Tailscale is stopped before the Mac
  sleeps. After wake, Tailbar waits for Wi-Fi and (when active) the built-in
  Xray TUN, then reconnects with the same exit node, so a lid close no longer
  breaks the network.
- **Network health and repair** (on by default): if Wi-Fi is up but the
  internet is not, Tailbar finds out why and fixes it the way you would by
  hand: stop Tailscale, restart Wi-Fi, restore Tailscale. Typical causes are a
  missing default route, a route into a dead tunnel, stale DNS, or a stuck
  exit node. **Reconnect Tailscale** and **Repair Network** are also in the
  menu. An active Xray TUN is treated as a client tunnel (repair does not
  bounce Wi-Fi while it is up).
- Direct Tailscale connection: the embedded background helper runs
  `tailscaled` directly with no external local proxy, while built-in Xray TUN
  remains the optional outer tunnel.
- **Built-in Xray-core v26.11.9:** VLESS (including REALITY and Vision), VMess,
  Trojan, Shadowsocks, Hysteria2, SOCKS5 and HTTP; TCP, WebSocket, gRPC,
  HTTPUpgrade and XHTTP transports; `geoip:` / `geosite:` routing with
  `geoip.dat` / `geosite.dat` bundled next to the binary. Runs TUN mode as the
  outer tunnel (with Tailscale on top or a Tailscale exit node inside it);
  SOCKS5/HTTP proxy inbounds exist in the config builder, while a system proxy
  mode is not exposed in the UI yet.
- **Subscriptions and servers:** add multiple subscription URLs (base64, plain
  URI list or Xray JSON), read `subscription-userinfo` traffic/expiry data and
  `Profile-Update-Interval` / `Profile-Title` headers, refresh manually or
  automatically on the subscription interval, and import share URIs, Xray
  JSON, `.json`/`.txt` files or clipboard text. Pasting a subscription URL in
  the import box creates a subscription. The server list has search and
  sorting by name, protocol, subscription or ping.
- **HWID headers:** a **Send HWID** toggle (off by default) sends a stable
  per-install device ID as `X-HWID` plus `X-Device-OS`, `X-Ver-OS` and
  `X-Device-Model` headers. Enable it manually for panels with an HWID device
  limit, then refresh the subscription after changing it.
- **Ping via Proxy GET:** tests each server through its own temporary Xray
  outbound with two HTTP GETs over a keepalive connection; the best time wins.
  The test URL and concurrency (default 10 at once, 1–50) are configurable;
  only HTTP 2xx counts and redirects are not followed.
- **Xray TUN networking:** a fail-closed pf anchor
  (`com.apple/tailbar-xray-failclosed`) blocks direct physical egress while
  Xray is enabled, including during startup, crash or restart; routes,
  markers and DNS are cleaned up on stop, quit, helper exit and wake. The
  watchdog handles the Xray TUN appearing or disappearing, while `tailscaled`
  follows the default-interface change through its own network monitor.
- **In-app updates:** **Settings → Tailbar updates** checks the official GitHub
  release feed and offers **Check for updates**, **Update to vX.Y.Z** and
  **Release notes**. The existing root helper downloads the release ZIP (capped
  at 200 MB) and its `.sha256` (capped at 1 MB), verifies the checksum,
  `codesign --verify --deep --strict`, expected identifiers and property lists,
  normalizes the extracted tree to `root:wheel` after `ditto` extraction
  (rejecting symlinks/special files before changing ownership, preserving
  contents and executable bits), installs `Tailbar.app` plus the embedded helper
  files, then restarts the helper and relaunches the app — no Terminal, manual
  unzip or `sudo` prompt.
  Installs are journaled: errors and interrupted phases roll back from backups
  (rollback failures are reported and backups retained for manual recovery).
  The previous app is kept as
  `/Applications/Tailbar.app.backup-update-<timestamp>-<shortid>`; only the
  newest two in-app `backup-update-*` bundles are kept, while installer backups
  (`Tailbar.app.backup-<timestamp>`) are untouched. The app adopts an
  in-progress helper update after launch/refresh and retries Xray Auto-connect
  when the helper becomes available; manual off/disable clears that retry. If
  the LaunchDaemon plist content changes, an ephemeral launchd job reloads it;
  otherwise the normal helper restart is used. Before relaunching after an
  update the app dismisses Settings/Diagnostics sheets and attached sheets,
  then a detached watcher waits for the old PID to exit (polling `kill -0` for
  up to 10 s, escalating to SIGTERM after 3 s and SIGKILL after 5 s) before
  opening the new app. On startup the helper also recovers a stale pre-update
  app process when `.installed` matches the current bundle, terminates only
  that stale process and opens the new app in the console user's GUI session
  without duplicating an already-running instance. In-app updates verify code
  signature **integrity** and identities, not an Apple publisher identity:
  ad-hoc community releases rely on the pinned GitHub repository over HTTPS and
  the release SHA-256 file; publisher authentication requires Developer ID
  signing/notarization.
- The same helper includes the route/DNS watchdog for direct Wi-Fi/Ethernet
  and built-in **Xray TUN** setups. The installer places this **one** embedded
  root helper as a single LaunchDaemon (`app.tailbar.helperd`), which runs both
  supervised shell workers as child processes and controls Xray over a
  root-owned Unix socket. One helper background item appears in **System
  Settings → General → Login Items & Extensions → Allow in Background** instead
  of the old two `.sh` document icons.

The top-left dot shows built-in Xray state only (green running, orange starting,
red failed); it does not verify proxy auth, CONNECT behavior, internet access,
DNS privacy, or the route to an exit node.

**v0.13.0 limitations:** TUIC is not supported; Clash YAML and sing-box JSON
imports are not supported (share URIs and Xray JSON are); the app UI runs
Xray in TUN mode and has no system proxy mode yet; imported raw Xray JSON
configs can be pinged only when a single proxy outbound can be extracted.
The legacy route helper and Xray exit-node redirection are IPv4-centric for
exit-node traffic; the pf anchor relies on the stock `/etc/pf.conf`
`anchor "com.apple/*"` wildcard. See [Xray architecture](docs/XRAY.md) and
[Networking](docs/NETWORKING.md) for details.

## Quick start

Requires **Apple Silicon** and **macOS 15+**, plus Homebrew `tailscale`.

### One-line install from GitHub Releases (recommended)

Install or upgrade `Tailbar.app` (and Homebrew `tailscale` if missing):

```sh
curl -fsSL https://raw.githubusercontent.com/s1ttt/tailbar-macos/main/install-release.sh | bash
```

The installer asks for **`sudo`** once to replace the single root LaunchDaemon
`app.tailbar.helperd` (root-owned copy in
`/Library/PrivilegedHelperTools/app.tailbar.helper/` including `TailbarHelper`,
`xray`, geodata and the two shell workers). Legacy two-script LaunchDaemons
are removed automatically. There is no separate services download;
`--with-services` is accepted as a deprecated compatibility alias. Upgrading
preserves existing settings, Tailscale state, exit-node preferences and Xray
profiles/subscriptions. After installing v0.10.1+, future updates can be
installed from **Settings → Tailbar updates** with one click (v0.10.2 hardened
that updater; v0.10.3 fixes the post-update relaunch by dismissing modal sheets
and waiting for the old PID to exit, and adds helper-side stale-app recovery;
v0.10.4 fixes the root-ownership validation failure after `ditto` extracted a
ZIP with a non-root CI uid; v0.10.5 clears stale failed-update errors left
after a manual install — the helper resets a persisted `.failed` status whose
target is older than or equal to the installed app version on startup and the
app ignores such stale failures, while fresh errors for a newer target are
still shown; v0.10.6 fixes in-app updates from a user-owned
`/Applications/Tailbar.app` created by manual installers — the root helper now
accepts a real non-root-owned existing app directory (still rejecting symlinks
and non-directories) while keeping extracted/staged/helper root checks strict;
v0.13.0 adds the menu bar Xray control center, the INCY-inspired Xray tab and
the native-matched `T` matrix icon/animation with a top-left Xray status dot,
and removes all legacy external Happ / INCY proxy and TUN code while preserving
Direct `/1` routing, Xray TUN, LAN route restore and colliding `/25` subnet
split-routes; v0.12.2 auto-recovers wedged exit nodes after sleep, probes faster after short
sleep and display sleep, and flags an outdated root helper after manual DMG
updates; v0.12.1 fixes colliding remote Tailscale subnet routes that overlap
the local LAN by automatically splitting them into half-prefix routes through
the Tailscale `utun` while keeping the local gateway pinned, and cleaning the
split routes up on disconnect, quit, or preference/network changes; v0.12.0 adds
favorite Xray servers, minimal subscription action controls and
an active-space-aware activation policy that keeps Tailbar `.regular` with a
Dock dot while a window is open on the current Desktop Space and `.accessory`
on full-screen Spaces, plus the `getpeereid()`-authorized `0666` helper socket
fix; v0.11.2 keeps Tailbar in accessory mode while Hide Dock is enabled so the
status menu opens cleanly over full-screen Spaces, polishes Dashboard toolbar
icon spacing and makes Settings compact and auto-resizing; v0.11.1 fixes the
status item menu in macOS full-screen Spaces; v0.11.0 adds the native tabbed
settings window and card-based diagnostics, polished main window and Xray UI,
restores the physical LAN subnet route on quit, and turns Xray **Send HWID**
off by default; includes all v0.10.2–v0.10.6 fixes).

**Important one-time install from v0.10.2–v0.10.5:** older installed helpers
cannot install v0.10.6+ in-app. The v0.10.2/v0.10.3 helper rejects the extracted
`Tailbar.app` with `Downloaded Tailbar.app ... is not owned by root`; the
v0.10.4/v0.10.5 helper rejects a user-owned existing bundle after a manual
install with `Existing Tailbar.app at /Applications/Tailbar.app is not owned by
root (changes rolled back)`. Install v0.13.0 once manually with the one-line
`install-release.sh` command below (or `./install-release.sh --version 0.13.0`
/ `./install.sh` from a source checkout). After that single manual install,
future in-app updates work normally for both user-owned (manual install) and
root-owned (in-app update) app bundles. For v0.10.4/v0.10.5 only, the
alternative is to make the existing app root-owned first
(`sudo chown -R root:wheel /Applications/Tailbar.app`) so the old helper can
install the fix in-app; the one-time manual v0.13.0 install is recommended.

### Manual DMG / ZIP install

1. Install [Homebrew](https://brew.sh/) and `brew install tailscale`.
2. Use the one-line installer above (recommended) so `Tailbar.app` and its
   single root helper `app.tailbar.helperd` are installed together with `sudo`.
   If you download the DMG/ZIP manually, drag `Tailbar.app` to **Applications**
   and then run `install-release.sh` (or `./install.sh` from a source checkout)
   so the helper LaunchDaemon is installed too. The app UI alone cannot modify
   root routes or start root `tailscaled`.
3. Open **Tailbar**; **Settings → Background helper** / **Diagnostics** shows
   the helper state. Turn on the Tailscale connection, complete sign-in if
   prompted, and select an exit node if desired. For Xray, open the **Xray**
   section to add a subscription or import a share URI/JSON config, then turn
   Xray on.

Upgrading from **Tailnet Bridge 0.5** (`TailscaleMenuBar.app`)? Remove the old
app and turn **Launch at login** on again; see
[Upgrading from 0.5](docs/INSTALL.md#upgrading-from-05-tailnet-bridge--tailscalemenubarapp).

The community binary is **ad-hoc signed, not Apple-notarized** unless the
release was built with a Developer ID identity. An ad-hoc signature provides
integrity only, not publisher authentication; in-app updates therefore anchor
trust in the pinned `s1ttt/tailbar-macos` GitHub repository over HTTPS and the
release SHA-256 file. Publisher authentication requires Developer ID signing
and notarization. macOS may require the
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
    UI -->|helper IPC status + Xray config| Helper["single root LaunchDaemon: app.tailbar.helperd"]
    Helper -->|child: tailscaled-wrapper.sh| Wrapper["bootstrap supervisor"]
    Helper -->|child: tailscale-watchdog.sh| Watchdog["route / DNS watchdog"]
    Helper -->|xray run| Xray["Xray TUN / proxy"]
    Wrapper -->|starts directly| TS
    TS -->|tailnet / exit node| Net["Your tailnet"]
    TS -->|underlay through Xray TUN when Xray is on| Xray
    Xray --> Internet["Internet / proxy server"]
    Watchdog -->|IPv4 /1 routes, scoped routes, DNS, pf fail-closed| Routes["macOS routing table + pf"]
    TS --> Routes
    UI -.->|"sleep / repair: stop, then restore"| TS
    UI -.->|"repair: restart Wi-Fi"| WiFi["Wi-Fi"]
```

Tailbar reads status and runs Tailscale commands: the ones you choose, plus
stopping Tailscale before sleep and restoring it afterwards. When network
repair is on, it may also restart Wi-Fi. The UI itself never changes routes
and needs no administrator rights. The embedded `TailbarHelper` is the only
root background item: the installer copies it, the embedded `xray` binary
with geodata, the worker scripts and the plist from the app bundle into
`/Library/PrivilegedHelperTools/app.tailbar.helper/` and starts the single
`app.tailbar.helperd` LaunchDaemon. It appends logs to
`/var/log/tailbar-tailscaled.log`, `/var/log/tailbar-route-watchdog.log` and
`/var/log/tailbar-xray.log`, and stops everything cleanly on `SIGTERM`/unload.
See its state in **Settings → Background helper** or **Diagnostics** (enabled,
installed but not running, not installed, or error). Closing the window keeps
the interface in the menu bar. **Quit** disconnects Tailscale
(`tailscale down`), stops Xray and exits Tailbar; with
`TAILBAR_FOLLOW_APP=1` (default in the installed helper plist), the wrapper
also stops `tailscaled` until Tailbar is opened again. Review helper behavior
in [Networking](docs/NETWORKING.md) and [Xray architecture](docs/XRAY.md).

## Privacy and scope

This repository contains synthetic examples only. The release app does not
bundle subscriptions, auth keys, tailnet data, route dumps, or any part of
the official Tailscale app. User-added Xray profiles, subscription URLs and
their credentials are stored locally in the app's support directory and sent
only to the endpoints you configure; subscription URLs and credentials are
never logged. The per-install HWID is generated locally and only sent when
**Send HWID** is enabled (off by default). Tailscale itself handles Tailscale authentication;
Xray handles proxied traffic. There is no project-specific analytics or
telemetry endpoint. The in-app updater contacts GitHub's release API and
release download assets only when you check for or install an update. The
automatic network repair checks reachability with an
HTTP request to `captive.apple.com`, the URL macOS itself probes; Xray ping
requests go only to a configurable test URL (default
`https://www.gstatic.com/generate_204`). Turning those features off stops the
requests.

The source is [BSD-3-Clause](LICENSE). Tailbar's code and artwork are its
own: the menu bar glyph and the Dock icon are drawn in code
(`TailbarGlyph`, `Resources/GenerateAppIcon.swift`), and the app neither
bundles nor reads any other app's images. It embeds the unmodified
Xray-core v26.11.9 binary, geodata and MPL-2.0 license text; see
[Third-party notices](THIRD_PARTY_NOTICES.md).

Tailscale is a trademark of Tailscale Inc. INCY and Happ belong to their
respective owners. Their names appear here only to say what Tailbar works
with. Tailbar is an independent project, not affiliated with, sponsored by,
or endorsed by any of them.

## Build and contribute

```sh
bash -n build.sh install.sh install-release.sh scripts/fetch-xray.sh \
  tailscaled-wrapper.sh tailscale-watchdog.sh diagnose-network.sh
./build.sh
./Tailbar.app/Contents/MacOS/Tailbar --self-test
codesign --verify --deep --strict Tailbar.app
```

The build requires Xcode Command Line Tools on Apple Silicon macOS 15+. It
compiles the app and `TailbarHelper`, embeds both tested shell scripts and the
single LaunchDaemon plist under `Contents/Resources/Helper/`, fetches the
pinned Xray-core v26.11.9 archive with SHA-256 verification (cached in
`.build/xray/`), embeds `xray`, `geoip.dat`, `geosite.dat` and the Xray license,
and signs the helper, Xray binary and app. Ad-hoc signing
(`CODESIGN_IDENTITY=-`) is the default and is sufficient; pass
`CODESIGN_IDENTITY="Developer ID Application: ..."` if you want a custom
signature for distribution. Self-tests cover the app, Xray and in-app updater
layers (757 passing checks in v0.13.0) without modifying routes, DNS, pf or VPN
settings.

`./install.sh` rebuilds, backs up an existing app bundle, installs
`Tailbar.app` in `/Applications`, removes legacy LaunchDaemons/scripts if
present, and installs/starts the single root helper `app.tailbar.helperd` with
`sudo`; it never installs the old two shell LaunchDaemons. See
[Contributing](CONTRIBUTING.md) for privacy and test guidance.
