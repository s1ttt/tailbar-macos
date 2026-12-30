# Changelog

## 0.13.2 — atomic subnet routes, Homebrew `sh.brew.tailscale` conflict fix & exit-node DNS health (2026-12-30)

- **Atomic `--accept-routes` on connect and wake:** tries plain `tailscale up`
  first without resetting saved prefs, and passes `--accept-routes` plus
  preserved prefs atomically inside `tailscale up --reset ...` whenever a reset
  is needed. Explicit user opt-out of *Use Tailscale subnets* is persisted and
  respected.
- **Prevent `sh.brew.tailscale` conflict from clobbering macOS DNS:**
  - `install.sh` and `install-release.sh` now unload and remove Homebrew's
    renamed `sh.brew.tailscale` LaunchDaemon (and user-level LaunchAgents).
  - `DaemonUpdate.swift` kickstarts `system/app.tailbar.helperd` directly when
    Tailbar's root helper is installed and never falls through to
    `brew services restart tailscale`.
  - `tailscaled-wrapper.sh` reclaims conflicting `sh.brew.tailscale` /
    `homebrew.mxcl.tailscale` LaunchDaemons and refuses to spawn a duplicate
    `tailscaled` if another process already holds `/var/run/tailscaled.socket`
    (preventing repeated `darwinConfigurator` teardowns that wiped macOS
    `100.100.100.100` DNS and bloated logs).
- **Exit-node DNS & competing daemon health checks:** `NetworkHealth` now
  detects `.missingExitNodeDNS` (exit node active with `CorpDNS` enabled while
  `scutil --dns` lacks `100.100.100.100`, triggering a Tailscale reconnect) and
  warns about `.competingTailscaleDaemon`.
- **Tests:** all app/Xray/updater self-tests and watchdog routing checks pass.
  Version `0.13.2` (build `26`).

## 0.13.1 — menu bar quick Exit Node toggle, account avatar, live updates and window frame fix (2026-12-29)

- **Quick Exit Node toggle in the menu bar:** added a compact `Exit Node`
  toggle row right between `Tailbar` and `Xray` in the menu bar header. It
  remembers the last exit node chosen in the `Exit Nodes >` submenu (or picks
  the first online exit node automatically) and hides itself when the tailnet
  has no exit nodes.
- **Native-matched account avatar:** replaced `NSMenuItem.subtitle` (which
  macOS 26+ suppresses `item.image` on) with a 2-line `attributedTitle` and a
  2× Retina circular `CGImage` avatar that asynchronously fetches and caches
  the Tailscale account's `ProfilePicURL` with a circular monogram fallback.
- **Live in-place menu bar updates:** status headers (`Tailbar`, `Exit Node`,
  `Xray`), account avatar/title, and submenu enabled states now update live
  while the menu bar dropdown is open — transitions like `Updating…` →
  `Connected` happen immediately without closing and reopening the menu.
- **Dashboard window geometry fix:** disabled `.fullScreenPrimary` on the
  accessory Dashboard window and clamped restored/shown window frames inside
  `screen.visibleFrame` (auto-healing wedged full-screen frames that overlapped
  the macOS menu bar).
- **Tests:** all app/Xray/updater self-tests and watchdog routing checks pass.
  Version `0.13.1` (build `25`).

## 0.13.0 — menu bar Xray control center, INCY-inspired Xray tab and native-matched icon (2026-12-24)

- **Menu bar Xray control center:** compact native-scale `Tailbar` and `Xray`
  toggle headers (`38×20 pt` switches, `34 pt` height, auto-stretching full menu
  width, truncated network warnings) plus an upgraded `Xray >` submenu with
  direct Favorites, per-subscription submenus (`Update` / `Ping Subscription`),
  `Ping Current` / `Ping Favorites` / `Ping All`, `Update All Subscriptions`,
  `Import from Clipboard`, and inline `Auto-connect Xray` /
  `Send Device ID (HWID)` toggles.
- **INCY-inspired desktop Xray tab:** calm tinted selection with a crisp accent
  border, clickable per-row Ping (`⚡` / colored latency pill), double-click to
  connect/switch, native macOS right-click context menu (`Connect`, `Ping`,
  `Favorite`, `Copy Share Link`, `Copy Endpoint`, `Copy JSON Config`,
  `Remove`), grouped subscription cards with 2-line headers and Ping Favorites,
  and a focused right-hand details pane without duplicate subscription cards.
- **Native-matched menu bar icon and animation:** classic `T` 3×3 dot matrix
  sized to match official Tailscale, crisp rounded-stroke Exit Node `→` arrow
  with knockout halo, 16-frame crisp binary connecting animation across all
  connect/switch transitions, and top-left built-in Xray status dot (green
  running, orange starting, red failed).
- **Clean Direct + built-in Xray architecture:** removed all legacy external
  Happ / INCY proxy and TUN code across the UI, `NetworkHealth`, `SleepWake`,
  `tailscaled-wrapper.sh` and `tailscale-watchdog.sh` while preserving Direct
  `/1` routing, Xray TUN, LAN route restore and colliding `/25` subnet
  split-routes.
- **Tests and docs:** `757` self-test checks and `124` watchdog routing checks
  pass. Version `0.13.0` (build `24`).

## 0.12.2 — wedged exit-node recovery after sleep and outdated helper detection (2026-12-23)

- **Auto-recovery for wedged exit nodes after sleep:** when an exit node is
  active and both HTTP probes fail while local routes and DNS look healthy,
  `classifyFailedInternetProbe` now classifies the issue as
  `.exitNodeUnreachable` and automatically reconnects Tailscale without
  touching Wi-Fi, even when DISCO (`tailscale ping`) still responds.
- **Faster recovery after short sleep and display sleep:** Tailbar observes
  `screensDidWakeNotification`, resets auto-repair limits and probe throttling
  on wake, and runs follow-up health probes at +8 s and +25 s (right after the
  watchdog's 20 s wake hold).
- **Outdated helper detection after manual DMG updates:** Tailbar compares the
  bundled `TailbarHelper` and `tailscale-watchdog.sh` against
  `/Library/PrivilegedHelperTools/app.tailbar.helper/` and shows an
  `Update required` warning with a `Copy Update Command` button in Settings
  and Diagnostics when they differ.
- **Tests and docs:** `719` self-test checks and `121` watchdog routing checks
  pass. Version `0.12.2` (build `23`).

## 0.12.1 — split-prefix routing for colliding Tailscale subnet routes (2026-12-21)

- **Automatic split-prefix routing for colliding subnet routes:** when an
  online Tailscale subnet router advertises a subnet overlapping the Mac's
  local LAN subnet and `--accept-routes` (`RouteAll`) is enabled with
  `Allow local network access` disabled, `sync_colliding_subnet_routes` splits
  the subnet into its two half-prefix routes (for example
  `192.168.1.0/25` + `192.168.1.128/25`) via the Tailscale `utun` while
  pinning the local gateway `/32` on the physical uplink. A gateway safety
  guard aborts the split if the gateway cannot be pinned, and the physical LAN
  route is never deleted.
- **Automatic cleanup:** `cleanup_colliding_subnet_routes` removes the split
  halves and any watchdog-owned gateway `/32` on Tailscale disconnect, Tailbar
  quit, enabling `Allow local network access`, disabling `--accept-routes`, or
  when the local subnet or Tailscale interface changes, preserving the local
  LAN route. Pre-existing gateway `/32` routes are left intact. Works in both
  standard Tailscale mode and Xray TUN outer mode.
- **Tests and docs:** `710` self-test checks and `121` watchdog routing checks
  pass (`67` new split-route tests). Version `0.12.1` (build `22`).

## 0.12.0 — favorite Xray servers, subscription controls, Dock dot and helper socket fix (2026-12-21)

- **Favorite Xray configs:** star any server to pin it in a top `Favorites`
  section above all subscriptions and at the top of the menu bar
  `Xray > Choose Profile` submenu. Favorites persist in the Xray store across
  subscription refreshes, remap by stable server identity when a panel
  regenerates profile IDs, and are pruned when the profile or subscription is
  removed.
- **Minimal subscription controls:** subscription headers expose quick Refresh
  and per-subscription Ping buttons plus a `...` menu with `Update`,
  `Ping Subscription`, `Pin to Top / Unpin`, `Copy URL`, `Auto-update`
  interval, `Edit…` and `Remove`. Pinned subscriptions sort above unpinned ones
  while preserving relative order, and a cleaner scrollbar gutter keeps the
  scrollbar from overlapping star or menu buttons.
- **Full native window plus Dock dot on Desktop and full-screen Space menu
  bar:** `desiredActivationPolicy(hideDockWhenClosed:hasVisibleWindow:hasWindowOnActiveSpace:)`
  combined with `NSWindow.isOnActiveSpace` and
  `NSWorkspace.activeSpaceDidChangeNotification` keeps Tailbar `.regular` with
  a lit Dock dot while a window is open on the current Desktop Space, and drops
  to `.accessory` when all windows are closed or when switching to a full-screen
  Space.
- **Helper socket permission fix after reboot / lock screen:**
  `/var/run/tailbar-helper.sock` now uses mode `0666` (`root:wheel`) with strict
  `getpeereid()` console-UID authorization on every connection, eliminating
  `Permission denied` errors when `TailbarHelper` starts at boot or on the lock
  screen.
- **Tests and docs:** `710` self-test checks and `54` watchdog routing checks
  pass. Version `0.12.0` (build `21`).

## 0.11.2 — full-screen Space menu fix, toolbar spacing and compact Settings (2026-12-20)

- **Keep `.accessory` activation policy while Hide Dock is enabled:** added
  `TailbarPreferences` (`hideDockWhenClosed` defaults to `true`) and
  `desiredActivationPolicy`. Opening Dashboard or Settings now applies the
  preference instead of forcing `.regular`, so the single persistent native
  `statusItem.menu` opens cleanly over full-screen Spaces even when Dashboard
  or Settings is open on another Desktop Space. `TransportDotView` ignores hit
  testing so it never steals status item clicks, and the dashboard window sets
  `.fullScreenPrimary` collection behavior.
- **Dashboard toolbar icon spacing:** added `ToolbarIconButton`, a 28 × 28 pt
  borderless button with template SF Symbol, native hover/active background
  feedback, tooltip, accessibility label and trailing margin for Diagnostics,
  Settings and Account. Added shared `DashboardMetrics` used by Dashboard,
  Xray list/details and Diagnostics cards for consistent padding, card corner
  radius, row insets and header spacing; enlarged the Xray add button to
  24 × 24 pt.
- **`Tailbar Settings` layout polish:** compact 600 pt window width, snug
  per-tab auto-resizing height from measured SwiftUI content within clamped
  bounds (preserving the top-left corner), balanced 124 pt label columns with
  24 pt margins and 18 pt section spacing, and inline `Reconnect` / `Repair` /
  `Apply` / background-helper action buttons on their rows.
- **Tests and docs:** `667` self-test checks and `54` watchdog routing checks
  pass. Version `0.11.2` (build 20).

## 0.11.1 — fix status item menu in full-screen Spaces (2026-12-20)

- **Fixed menu bar icon highlighting without opening its menu in macOS
  full-screen Spaces:** replaced the per-refresh `statusItem.menu = NSMenu()`
  reassignment with one persistent `statusMenu: NSMenu` populated in place via
  `populateStatusMenu(_:status:)` and `menuNeedsUpdate(_:)`, with mutation
  guarded while the menu is tracking. Reassigning `statusItem.menu` while the
  full-screen menu bar was revealing/tracking cancelled the menu popup.
- **Matched native Tailscale's activation policy:** set
  `LSUIElement = true` in `Resources/Info.plist` and start in `.accessory`
  mode, opting into `.regular` only when Dashboard or Settings is explicitly
  opened. Closing the last window returns to `.accessory` when
  `hideDockWhenClosed` is enabled; status item clicks do not activate the app
  or switch Spaces.
- **Tests and docs:** `656` self-test checks (including persistent status menu
  identity, in-place repopulation and tracking guards) and `54` watchdog
  routing checks pass. Version `0.11.1` (build 19).

## 0.11.0 — native macOS UI polish, subscription-grouped Xray and LAN restore (2026-12-20)

- **Native tabbed `Tailbar Settings` window:** replaced the old scattered
  settings sheet with a proper macOS window containing `General`, `Xray`,
  `Updates` and `About` tabs, a two-column Preferences grid, and a card-based
  `Diagnostics` view.
- **Main window polish:** 220pt sidebar, solid accent selection, an
  Active/Recommended Exit Node card, grouped `Tailscale addresses` and
  `Details` cards, unified English UI, and a cleaner `Network Tools >` /
  `Xray >` menu bar.
- **Redesigned `Xray` tab:** compact single-row header with inline switch,
  collapsible subscription-grouped server sections (preserving subscription
  separation and original order with `Default` sort, with no country
  grouping), inline subscription refresh, a unified `Server Details` card
  with `Connect / Use Server` and a single `Ping`, and modal sheets for
  Import and Add Subscription.
- **LAN route watchdog fix:** if Homebrew `tailscaled` deletes the physical
  Wi-Fi/Ethernet connected LAN subnet route (for example `192.168.1.0/24`) on
  `tailscale down` or Quit, the watchdog now detects the missing route and
  restores it automatically.
- **Xray `Send HWID` is now off by default:** new installs and existing
  stores without a saved `sendHWID` key no longer send `X-HWID` / device
  headers unless the toggle is enabled manually; the stable per-install
  device ID is still generated and stored locally, and an explicit saved
  `true`/`false` value is preserved.
- **Tests and docs:** `650` self-test checks and `54` watchdog routing checks
  pass in this release. Updated `README.md`, `docs/README.ru.md`,
  `docs/INSTALL.md`, `docs/XRAY.md` and release notes. Version `0.11.0`
  (build 18).

## 0.10.6 — fix in-app updates from user-owned Tailbar.app (2026-12-16)

- **Fixed `Existing Tailbar.app at /Applications/Tailbar.app is not owned by
  root (changes rolled back)`:** manual installs (`install-release.sh` /
  `install.sh`) create `/Applications/Tailbar.app` owned by the console user
  (for example `michael:staff`), while only helper files and the plist are
  root-owned. The root helper validated the existing app with the strict
  root-ownership directory check and rejected the legitimate user-owned bundle
  before replacing it. A dedicated
  `requireExistingAppDirectoryNotSymlink` check now accepts user-owned real
  directories at the expected absolute standardized `Tailbar.app` path while
  still rejecting missing paths, regular/special files and symlinks. It is
  used for both the initial check and the check before renaming the app to a
  backup; extracted/staged/helper/work-dir/plist/journal checks remain
  root-only. Rollback restores the old user-owned app by rename, and the root
  helper can prune user-owned `backup-update-*` backups it created.
- **One-time manual install required from v0.10.4/v0.10.5 (and older):** the
  old installed helper still performs the strict existing-app check and will
  fail in-app update to v0.10.6. Install v0.10.6 once manually via
  `install-release.sh` (or `./install-release.sh --version 0.10.6` /
  `./install.sh`); afterwards in-app updates work for both user-owned and
  root-owned app bundles. Alternative for v0.10.4/v0.10.5 only:
  `sudo chown -R root:wheel /Applications/Tailbar.app` lets the old helper
  install the fix in-app, but the manual one-time v0.10.6 install is
  recommended. Includes all v0.10.2–v0.10.5 fixes.
- **Tests and docs:** added pure root-mode ownership tests (injectable
  `euid`/`lstat`) and temporary integration tests for user-owned existing app
  install/backup/rollback and symlink rejection without changes; `610`
  passing self-test checks. Updated release notes, README, Russian docs,
  install docs, `install-release.sh` help examples and version `0.10.6`
  (build 17).

## 0.10.5 — clear stale failed update status after manual install (2026-12-16)

- **Fixed stale `Downloaded Tailbar.app ... is not owned by root` error in
  Settings:** after a failed v0.10.2/v0.10.3 in-app update and a later manual
  install (for example v0.10.4), the persisted `.failed` status for the old
  v0.10.3 target was replayed to the app on every refresh. Shared
  `classifyAppUpdateStatus` now ignores `.failed` statuses whose target is not
  newer than the installed app (`target <= installed`), so stale errors no
  longer reappear. Failed statuses for a newer target, or without a valid
  target version, are still surfaced; active/installed polling and relaunch
  behavior are unchanged.
- **Helper startup cleanup:** on startup, a persisted `.failed` status whose
  explicit target is older than or equal to the installed
  `/Applications/Tailbar.app` version is reset to `.idle` (target, message and
  error cleared, `updatedAt` refreshed), persisted durably, and logged as
  `update: cleared stale failed status for vX (installed vY)`. Newer-target
  failures are kept, missing/invalid target versions are left untouched, and a
  retained recovery journal (incomplete rollback) blocks cleanup so journals
  and backups are never discarded.
- **Tests and docs:** added shared classification/cleanup tests plus temporary
  helper-startup integration tests with injectable paths (stale failed → idle +
  persisted, newer failed kept, journal blocks cleanup, interrupted install
  recovery unchanged); `582` passing self-test checks. Updated release notes,
  README, Russian docs, install docs and version `0.10.5` (build 16). Includes
  all v0.10.2–v0.10.4 fixes; updating from v0.10.4 via **Settings → Tailbar
  updates** works in-app (the v0.10.4 helper already normalizes ownership) and
  also exercises auto-relaunch.

## 0.10.4 — fix in-app update root-ownership failure (2026-12-16)

- **Fixed `Downloaded Tailbar.app ... is not owned by root`:** the root helper
  extracts the release ZIP with `ditto -x -k`, which preserved the non-root uid
  stored in the archive (for example the CI runner uid) instead of making the
  extracted bundle root-owned. The root-mode `lstat` validation then rejected
  its own extracted app and nested files, so in-app updates from v0.10.2 and
  v0.10.3 failed. After extraction the helper now recursively preflights the
  whole tree with `lstat` without following symlinks (rejecting symlinks,
  special files and invalid entry names before any change) and normalizes all
  extracted regular files and directories to `root:wheel` (uid 0, gid 0) before
  root-owned validation; contents and executable/permission bits are preserved.
  The `ditto`-staged app and helper file backups are normalized the same way.
  Symlink/special-file rejection and root-owned checks are unchanged.
- **Includes all v0.10.3 fixes:** in-app relaunch modal-sheet dismissal,
  PID-aware watcher and helper stale-app recovery.
- **Tests and docs:** added pure root-mode ownership tests with injectable
  `lstat`/`chown`/`geteuid` and a temporary `ditto` extraction integration
  harness (`562` passing self-test checks), updated release notes, README and
  install docs. Manual one-time install of v0.10.4 from v0.10.2/v0.10.3 is
  required because the old installed helper still fails on the same ownership
  check; future in-app updates work after it.

## 0.10.3 — in-app relaunch recovery and stale-app cleanup (2026-12-16)

- **Fixed v0.10.2 in-app update relaunch:** while the Settings sheet was open,
  `NSApp.terminate(nil)` was aborted by AppKit (`App termination blocked by
  modal sheet`), the old PID stayed alive and `open -a` could not launch the
  new bundle. The app now clears `model.sheet`, ends attached sheets/aborts a
  modal session, lets SwiftUI/AppKit finish dismissal and terminates with
  `.terminateNow` (without disconnecting Tailscale/Xray). The detached shell
  watcher now receives the old PID and polls `kill -0` every 0.1 s for up to
  10 s, escalating to `SIGTERM` after 3 s and `SIGKILL` after 5 s, and only
  then runs `open -a /Applications/Tailbar.app` (`open -n` fallback).
- **Helper-side stale-app recovery (upgrade from v0.10.2/older buggy builds):**
  after normal startup recovery, a helper seeing persisted `.installed`
  status matching the current app version waits a short grace period, then
  identifies stale Tailbar.app GUI processes (started before `updatedAt` or
  launched from a different/backup bundle path), ignoring helper/xray/shells
  and its own PID. Stale processes get `SIGTERM`, then `SIGKILL` if needed;
  the new app is opened only if the current app is not already running, via
  `/bin/launchctl asuser <consoleUID> /usr/bin/open -a /Applications/Tailbar.app`.
  The recovery is idempotent, logs its actions, leaves `.installed` on failure
  and does nothing on the live v0.10.2 state where the app started after
  `updatedAt` from the current bundle.
- **Tests and docs:** added pure self-tests for relaunch command generation
  and stale-process parsing/selection (`540` passing checks), plus updated
  README/INSTALL/release notes.

## 0.10.2 — updater hardening, recovery and exit-node route fix (2026-12-16)

- **Exit-node routing (R1, parallel fix):** the route watchdog now reliably
  detects and creates the `0.0.0.0/1` Tailscale half-route for exit-node mode
  without relying on a netmask check and without a `route change` that could
  alter the `/0` default route.
- **Helper restart / Xray auto-connect (R2):** after installing an update the
  old helper persists the `.restarting-helper` phase before shutting down; the
  new helper verifies the installed app version and helper files, then reports
  `.installed` only after it is actually running. The app retries Xray
  Auto-connect while a pending launch attempt has not succeeded (for example
  while the helper is unavailable during restart), and clears that pending state
  on success, configuration errors, manual toggles or disabling Auto-connect.
- **Honest code-signature verification (R3):** the updater verifies
  `codesign --verify --deep --strict` integrity, the expected identifiers
  (`app.tailbar.menubar`, `app.tailbar.helper`, `app.tailbar.xray`) and, when a
  Developer ID signature is present, consistent TeamIdentifier/Authority across
  all three components. Ad-hoc releases still have no Apple publisher
  authentication: trust is anchored in the pinned GitHub repository
  (`s1ttt/tailbar-macos`) over HTTPS plus the release SHA-256 file; publisher
  authentication requires Developer ID signing and notarization.
- **Durable journaled rollback/recovery (R4):** before changing installed files
  the helper writes a root-only transaction journal with target version, work
  directory, app backup path, helper file backups and phase. On restart it rolls
  back interrupted update phases from the journal, verifies app version and
  helper files for `.restarting-helper` before finalizing `.installed`, logs
  rollback errors and keeps backups for manual recovery when rollback is
  incomplete. Normal install errors also report rollback failures instead of
  swallowing them.
- **Disk hygiene and download limits (R5):** stale root-owned `work-*`
  directories under `/Library/Application Support/Tailbar/update` are cleaned on
  helper start and before each update. In-app app backups now use
  `/Applications/Tailbar.app.backup-update-<timestamp>-<shortid>` and only the
  newest two in-app `backup-update-*` bundles are retained (installer/user
  backups with other names are untouched). Downloads are capped at 200 MB for
  the ZIP and 1 MB for release metadata/checksum files.
- **Safe staging and TOCTOU hardening (R6):** app staging happens inside the
  private 0700 UUID `work-*` directory instead of a predictable path in
  `/Applications`; existing app/helper paths are checked with `lstat` (directory,
  not symlink), backup paths are timestamp+random and checked absent, and app
  swaps use atomic renames with EXDEV/error reporting.
- **Loader/plist/fsync hardening (R7):** curl follows at most 5 HTTPS-only
  redirects and enforces size limits; both Info.plist and the LaunchDaemon plist
  template are validated with `plutil -lint` before any change; atomic file
  copies fsync before rename and close descriptors correctly. If the
  LaunchDaemon plist content actually changes, an ephemeral one-shot launchd job
  reloads it via bootout/bootstrap and removes its own job/plist; unchanged
  plists keep the normal helper restart.
- **Update polling and state adoption (R8):** the app's polling deadline is
  extended to 30 minutes with a 120 s helper-unreachable timeout; on launch and
  refresh it queries helper `updateStatus` to adopt in-progress updates, shows
  progress, resets on already-installed targets and surfaces failures. Starting
  an update respects the shared busy state (network/command/login/repair/daemon
  update).
- **Dynamic helper file installation (R9):** future updates install every
  regular file from `Contents/Library/HelperTools/**` and
  `Contents/Resources/Helper/**` (plist template installed only to
  `/Library/LaunchDaemons/app.tailbar.helperd.plist`) with validated safe paths,
  no symlinks, executable/data modes 0755/0644 and required core-file checks.
- **Self-tests:** expanded for helper bundle planning, code-signature identity
  parsing/validation, recovery/journal classification, backup retention,
  polling limits and helper status adoption (520 passing checks); an external
  temporary-directory integration run also exercised the real GitHub download,
  install, restart finalize and interrupted recovery without touching the live
  system.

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
