# Changelog

## 0.10.1 — exit-node routing fix and in-app updates (2026-12-16)

- **Exit-node route leak without Xray:** `tailscale-watchdog.sh` detected
  `0.0.0.0/1` via `route -n get 0.0.0.1`, which falls back to the physical
  default route (`en0`) when the `/1` route is absent. The watchdog treated
  that fallback as an existing route and skipped installing `0.0.0.0/1`,
  sending the lower half of IPv4 directly through Wi-Fi/Ethernet instead of the
  exit node. `exact_half_if` now accepts the result only when `route -n get`
  reports netmask `128.0.0.0`; otherwise it returns empty and the watchdog
  installs `0.0.0.0/1` via the Tailscale `utun`. Both `/1` halves again go
  through the exit node, the scoped default route for the `tailscaled` underlay
  is unchanged, and Xray mode is unaffected.
- **In-app updates:** **Settings → Tailbar updates** checks the official
  `s1ttt/tailbar-macos` GitHub release and offers **Update to vX.Y.Z**. The
  existing root helper downloads the release ZIP and `.sha256`, verifies
  SHA-256 and `codesign --verify --deep --strict`, atomically installs
  `Tailbar.app` plus `TailbarHelper`, `xray`, geodata, worker scripts and the
  LaunchDaemon plist (with rollback on failure), restarts the helper and
  relaunches the app. No Terminal, manual unzip or `sudo` prompt is needed; the
  previous app is kept as `/Applications/Tailbar.app.backup-<timestamp>`.
  Self-tests: 478 passing.

## 0.10.0 — built-in Xray TUN, subscriptions and server ping

- **Embedded Xray-core v26.11.9 (MPL-2.0):** `build.sh` fetches the pinned
  Xray archive/geodata via `scripts/fetch-xray.sh` (SHA-256 verified) and
  embeds `xray`, `geoip.dat`, `geosite.dat` and `Xray-LICENSE` in `Tailbar.app`;
  the single helper installs them into
  `/Library/PrivilegedHelperTools/app.tailbar.helper/`. Supports VLESS
  (Reality/Vision), VMess, Trojan, Shadowsocks, Hysteria2, SOCKS5 and HTTP;
  TCP/WS/gRPC/HTTPUpgrade/XHTTP transports; `geoip:`/`geosite:` routing.
- **Xray UI, store and subscriptions:** profiles and imported Xray JSON
  configs, multiple subscriptions (base64, plain URI list, Xray JSON),
  `subscription-userinfo` metadata, `Profile-Update-Interval` and
  `Profile-Title` headers, manual and interval-based auto-refresh, import of
  share URIs/JSON/`.json`/`.txt` files, clipboard paste, and pasted
  subscription URLs in the import box; server list with search and sorting
  (name, protocol, subscription, ping).
- **HWID headers:** `Send HWID` toggle sends a stable per-install ID as
  `X-HWID` plus `X-Device-OS`, `X-Ver-OS` and `X-Device-Model` headers when
  fetching subscriptions, with clear HWID gate errors.
- **Ping via Proxy GET:** temporary per-server Xray outbounds, keepalive with
  two HTTP GETs, best time wins, default 10 concurrent servers (1–50), custom
  test URL, 2xx-only results, no redirects, cancellation. Imported raw JSON
  configs are pingable when a single proxy outbound can be extracted.
- **Xray TUN outer tunnel:** Tailscale runs on top of Xray TUN (or inside a
  Tailscale exit node) with scoped tailscaled underlay routes, tailnet/MagicDNS
  pinning, Happ/INCY conflict handling, fail-closed pf anchor
  `com.apple/tailbar-xray-failclosed`, root-owned state/marker files, cleanup
  on stop/quit/helper exit/crash/wake, and TUN appear/disappear resilience.
- **Reliability:** single helper without `SMAppService`/Developer ID fallback;
  fixed fail-closed loopback blocking, tailscaled route-mode/restart races,
  exit-node route churn and accept-routes restore. Self-tests: 448 passing.
- **Limitations:** no TUIC; no Clash YAML/sing-box JSON imports; no system
  proxy mode; ad-hoc signing without notarization; `sudo` required to install
  the helper. Xray profile data is stored locally; subscription secrets are
  never logged.

## 0.9.0 — single embedded root helper, Happ/INCY/direct exit-node fixes

- Replaced the two separate root LaunchDaemons (`app.tailbar.tailscaled-wrapper`
  and `app.tailbar.route-watchdog`, which appeared as two shell-script document
  icons in Login Items & Extensions) with one embedded root helper
  `TailbarHelper`, installed as a single LaunchDaemon `app.tailbar.helperd`.
  The helper supervises the existing tested `tailscaled-wrapper.sh` and
  `tailscale-watchdog.sh` as child processes from the app bundle, keeps both
  existing log files, restarts children on unexpected exit, and forwards
  `SIGTERM`/unload for clean tailscaled shutdown and route/DNS cleanup.
- One uniform mechanism for every build: the installers copy the embedded
  helper/workers to `/Library/PrivilegedHelperTools/app.tailbar.helper/` and
  install/start `/Library/LaunchDaemons/app.tailbar.helperd.plist` (requiring
  `sudo`). No `SMAppService`/Developer ID branch and no separate services
  tarball.
- App integration: **Settings → Background helper** and **Diagnostics** show
  enabled / installed but not running / not installed / error, with a button to
  open Login Items & Extensions.
- `build.sh` embeds and signs the helper, scripts and LaunchDaemon plist
  template; ad-hoc signing remains the default.
- `install.sh` and `install-release.sh` idempotently boot out and remove legacy
  `app.tailbar.*`, `homebrew.mxcl.tailscale`, `local.tailscale-watchdog`,
  `app.tailnetbridge.*`, a previous `app.tailbar.helperd`, and old
  `/usr/local/libexec/tailbar` scripts before installing the single new helper.
  `install-release.sh --with-services` remains a deprecated compatibility
  alias.
- `tailscale-watchdog.sh` now reacts within ~1–2 s, supports exit nodes over
  Happ TUN (redirecting Happ's public IPv4 prefixes to Tailscale with
  interface-scoped endpoint routes so `tailscaled` UDP/DERP stays alive),
  installs an interface-scoped default via `en0` in direct Wi-Fi mode so
  `tailscaled` underlay sockets are not blackholed, and keeps MagicDNS above
  INCY's Fake-IP resolver via a temporary `scutil` DNS override.
- UI: local proxy label now distinguishes Happ vs INCY on `:10808`; the false
  macOS Screen Time warning is hidden while a local proxy is active; prefs are
  restored even when `tailscale up --reset` fails; Settings/Diagnostics show
  the single background-helper status.
- Self-tests: 80 passing checks.

## 0.8.1 — pin INCY `198.18.0.0/16` subnet against Tailscale exit-node overlap

- `tailscale-watchdog.sh` now keeps `198.18.0.0/16` pinned to INCY's active
  `utun` whenever INCY TUN (`198.18.0.2`) is up, preventing Tailscale's
  exit-node router from hijacking INCY's DNS (`198.18.0.1`) and fake-IPs into
  Tailscale's tunnel.

## 0.8.0 — direct Wi-Fi exit nodes & in-app `tailscaled` updates

- **Direct Wi-Fi / Ethernet exit nodes without a proxy:** `tailscale-watchdog.sh`
  now installs IPv4 `/1` split routes (`0.0.0.0/1` and `128.0.0.0/1`) via
  Tailscale's `utun` on ordinary Wi-Fi/Ethernet (as well as INCY TUN), keeping
  the physical default route intact for `tailscaled`'s `IP_BOUND_IF` underlay
  sockets and immediately restoring the physical default route via `scutil` /
  saved gateway if `tailscaled` deletes it when clearing an exit node.
- **In-app `tailscaled` updater:** Settings and the menu bar now show the
  running vs available Homebrew `tailscale` version, let you check for updates,
  and run `brew upgrade tailscale` (automatically routing through an active
  INCY/Happ local proxy when present). `tailscaled-wrapper.sh` watches the
  `/opt/homebrew/opt/tailscale` symlink and restarts `tailscaled` onto the new
  binary automatically without a sudo prompt (plain `brew services` falls back
  to macOS's standard administrator prompt).
- Added **Allow local network access (with exit node)** toggle to Settings.

## 0.7.0 — stability with Happ/INCY, clean quit, and simpler GitHub install

- **Stop Wi-Fi restart races on mobile hotspots + Happ/INCY:** automatic
  network repair no longer bounces Wi-Fi on transient `captive.apple.com`
  timeouts or while an INCY/Happ tunnel is active. Unreachable exit nodes
  reconnect Tailscale only; local route/DNS breakage is confirmed for 20 s
  before repairing.
- **Happ TUN + wake hardening:** recognizes Happ TUN (`169.254.10.x`) alongside
  INCY TUN (`198.18.x`), checks that the physical uplink interface actually has
  an IPv4 address after wake, and warns if a second Tailscale client (e.g. the
  official Network Extension) is active simultaneously.
- **Clean Quit & app-managed daemon:** `Quit` now disconnects Tailscale
  (`tailscale down`) before exiting. The optional `tailscaled-wrapper.sh`
  follows Tailbar's lifecycle by default (`TAILBAR_FOLLOW_APP=1`), stopping
  `tailscaled` cleanly when Tailbar exits and starting it again on launch.
- **Hardened wrapper & route helper:** debounced proxy port transitions (~20 s
  loss / ~10 s gain), `SIGKILL` shutdown fallback, command timeouts, Happ TUN
  awareness, automatic `/1` cleanup if `tailscaled` or its `utun` dies, and
  backoff against external route deletion loops.
- **Simpler GitHub Releases:** automated tag-based releases now publish a
  drag-to-Applications `.dmg`, `.zip`, optional `-services.tar.gz`, and
  `SHA256SUMS.txt`, paired with the one-line `install-release.sh` installer.

## 0.6.0 — sleep and network recovery

- Renamed to **Tailbar** (`Tailbar.app`, identifier `app.tailbar.menubar`,
  services `app.tailbar.*`). See INSTALL.md for upgrading from 0.5.
- Tailbar's own artwork: a nine-dot "bridge" glyph in the menu bar
  (connected, exit node, exit node not answering, warning, connecting) and a
  matching Dock icon, both drawn in code. The app no longer reads images from
  the official Tailscale app and contains no third-party code.

- Sleep and wake handling (Settings → Sleep and wake, on by default): with
  INCY/Happ keeping their VPN up during sleep, the app stops Tailscale before
  sleep, waits after wake for Wi-Fi (no deadline, so a hotspot joined by hand
  later still works) and the client's TUN/proxy, then reconnects with the same
  exit node and checks it with `tailscale ping`.
- **Reconnect Tailscale** in the menu bar menu and Settings runs the same
  cycle on demand.
- Network health and repair (Settings, on by default): detects Wi-Fi up but no
  working internet after changing networks, quitting INCY/Happ or turning an
  exit node off. The causes covered: a missing default route, a route into a
  dead tunnel, stale INCY/Tailscale DNS, a stuck exit node, or no answer from
  `captive.apple.com`. The repair stops Tailscale, restarts Wi-Fi and restores
  Tailscale with the same exit node, at most twice automatically. **Repair
  Network** in the menu, Settings and Diagnostics runs it on demand.
- The route helper restores a missing default route from the Wi-Fi gateway.
- The INCY TUN route helper detects a wake, drops its `/1` routes at once,
  and waits 20 s before adding them back.

## 0.5.0 — first public preview

- macOS menu bar and window interface for a separate Homebrew `tailscaled` daemon.
- Device list, search, exit-node controls, connection status, diagnostics, and preferences.
- Automatic local proxy detection for INCY/Happ listeners on ports 10808, 10809, and 10820.
- Top-left status dot: amber when the client app is running without a local listener;
  green when a local listener is available. The Dock icon has a permanent green
  identity dot.
- Optional bootstrap wrapper and IPv4 INCY TUN route helper are included as
  advanced, separately installed scripts.
- Quit closes the interface while leaving the daemon running.

This is a preview for Apple Silicon macOS 15+. The binary is ad-hoc signed,
not notarized. See [installation](docs/INSTALL.md) and [networking limitations](docs/NETWORKING.md).
