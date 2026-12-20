# Xray integration architecture

Tailbar embeds Xray-core v26.11.9 (MPL-2.0) as the outer tunnel: Xray TUN is
the underlay, and Tailscale runs on top of it (or directly through the local
network when Xray is disabled). This document covers the embedded binary,
helper IPC, `XraySupervisor`, the PR7 network guard / routing / fail-closed
layer and DNS behavior. The app's **Xray** section and menu-bar submenu
provide the profile/subscription, HWID, ping and TUN on/off UI (v0.10.0).
**Send HWID** is off by default: the per-install device ID is still generated
and stored locally, but `X-HWID` and device metadata headers are only sent when
the toggle is enabled manually for panels with an HWID device limit; refresh
the subscription after changing it.

## Embedded binary and licensing

- `scripts/fetch-xray.sh` downloads the official
  `Xray-macos-arm64-v8a.zip` from the Xray-core `v26.11.9` GitHub release,
  verifies the pinned SHA-256 of the archive and of the extracted files, and
  extracts `xray`, `geoip.dat` and `geosite.dat` into `.build/xray/`
  (untracked).
- `build.sh` copies the verified `xray` into
  `Tailbar.app/Contents/Library/HelperTools/xray` (sibling of `TailbarHelper`)
  together with `geoip.dat` and `geosite.dat` (Xray resolves geodata relative
  to its executable), and signs `xray` with the same identity as the helper
  and app.
- The license is bundled as
  `Tailbar.app/Contents/Resources/Licenses/Xray-LICENSE`; see
  `THIRD_PARTY_NOTICES.md` for the source tag and MPL-2.0 notice.
- `install.sh` / `install-release.sh` verify and install both binaries into
  `/Library/PrivilegedHelperTools/app.tailbar.helper/` as `root:wheel` mode
  `0755`. The app bundle's `TailbarHelper` resolves `xray` as its sibling.

## IPC protocol

Single Unix-domain socket: `/var/run/tailbar-helper.sock`.

- The helper creates the socket owned by `root` with group set to the console
  user's primary group (falling back to `wheel`) and mode `0660`.
- Every accepted connection is checked with `getpeereid()`. Only `uid 0`, the
  current console user (`/dev/console` owner), or an explicit development
  override `TAILBAR_ALLOWED_UID` may connect. All others are closed and logged.
- One newline-terminated JSON request and one newline-terminated JSON response
  per connection. Maximum message size is 4 MiB; server read timeout is 10 s.
- No shell commands or filesystem paths are accepted from clients. The start
  action carries the Xray configuration inline as a JSON object; the helper
  chooses the binary path, config path, state path, log path and temp paths
  itself.

Request:

```json
{"version":1,"id":"<request-id>","action":"start","configId":"<optional-id>","config":{"inbounds":[],"outbounds":[]}}
```

Actions:

| Action | Extra fields | Result |
| --- | --- | --- |
| `start` | `config` (JSON object), optional `configId` (≤128 chars, no control chars) | Validates, persists and starts Xray; returns `status` |
| `stop` | none | SIGTERM (up to 5 s), SIGKILL if needed; disables supervision, releases fail-closed guard, removes config, returns `status` |
| `status` | none | Returns current `status` |

Response:

```json
{"version":1,"id":"<request-id>","ok":true,"status":{"state":"running","pid":1234,"uptimeSeconds":5,"configId":"profile-1","failClosed":true,"tunInterface":"utun8","routesReady":true}}
```

Errors use `ok:false` with `errorCode` one of `invalidRequest`,
`unsupportedVersion`, `unauthorized`, `validationFailed`, `startFailed`,
`stopFailed`, `internalError`, plus a human-readable `error`.

Status states: `disabled`, `starting`, `running`, `failed`. `lastError` is set
on failures; `uptimeSeconds` and `pid` are present while running; `configId`
is returned whenever the client supplied one for the active config. PR7 added
optional `failClosed`, `tunInterface` and `routesReady` fields; existing
clients that omit/ignore them remain compatible and the protocol version is
still `1`.

App-side client: `Sources/XrayHelperClient.swift` (`XrayHelperClient`) provides
`start(config:configId:)`, `stop()` and `status()` with connect/read/write
timeouts and typed `XrayHelperClientError` errors (including can't-connect when
the socket is missing or refused). Shared wire types live in
`Sources/XrayHelperProtocol.swift`; shared pure network models/policy live in
`Sources/XrayNetwork.swift`.

## Xray TUN → Tailscale architecture (PR7)

When Xray is enabled the data path is:

```
apps / normal sockets
  ├─ public internet (exit-node off) ──► Xray TUN utunN (172.19.0.x) ──► Xray proxy ──► proxy server
  │                                           (Xray autoOutboundsInterface=auto, bound to physical uplink)
  ├─ public internet (exit-node on) ──► Tailscale utun ──► WireGuard/DERP packets
  │                                           └─ scoped default/host routes on Xray utun ──► Xray TUN ──► proxy server
  └─ tailnet 100.64.0.0/10, fd7a:115c:a1e0::/48, subnet routes
                                              ──► Tailscale utun ──► tailscaled underlay via Xray TUN
```

Key points:

- **Xray TUN detection**: the helper's guard and `tailscale-watchdog.sh` match
  utun addresses against the active profile's TUN gateways (IPv4 and IPv6,
  both gateway address and Xray's adjacent local IPv4 address, e.g.
  `172.19.0.1` / `172.19.0.2`). The default profile uses
  `172.19.0.1/30` and `fdfe:dcba:9876::1/126`. INCY (`198.18.0.2`) and Happ
  (`169.254.10.*`) detection is unchanged and disjoint.
- **Xray-core macOS routing detail**: with `autoSystemRoutingTable:
  ["0.0.0.0/0","::/0"]` Xray's darwin TUN expands the defaults into eight
  protected prefixes (`1/8,2/7,4/6,8/5,16/4,32/3,64/2,128/1` and the IPv6
  equivalents) via its gateway rather than a literal `/0`. Xray's own
  outbound sockets are bound by `autoOutboundsInterface: "auto"` to the
  physical uplink, avoiding a loop. The watchdog therefore treats those
  protected prefixes as Xray's default route and reconciles them on top of
  Xray's own routes.
- **Default interface for tailscaled**: the watchdog installs an unscoped
  default route via the Xray TUN, keeps an interface-scoped default on the
  physical uplink (for Xray's own bound sockets), and demotes/removes the
  physical unscoped default. `tailscaled-wrapper.sh` observes the `routes-ready`
  marker and restarts tailscaled once (debounced/capped) when the route mode
  changes, so `tailscaled` binds its underlay sockets to the Xray TUN rather
  than the physical NIC.
- **Exit node**: `0.0.0.0/1` and all Xray protected IPv4 prefixes
  (`128.0.0.0/1` included) are redirected to the Tailscale utun, matching the
  existing direct/Happ exit-node behavior. Because those routes would loop
  tailscaled's own underlay, the watchdog installs an interface-scoped default
  on the Xray TUN plus scoped host routes for Tailscale endpoints (DERP/STUN/
  WireGuard peers collected from `tailscale debug netmap`) via the Xray TUN.
  With exit-node off the protected prefixes and default go back through the
  Xray TUN.
- **Tailnet routes**: `100.64.0.0/10` (covers MagicDNS `100.100.100.100`) and
  `fd7a:115c:a1e0::/48` are pinned to the Tailscale utun. Tailscale subnet
  routes installed by tailscaled are more specific than Xray's protected
  prefixes and continue to use the Tailscale utun.
- **Xray DNS / MagicDNS**: Xray's macOS TUN does not set system DNS.
  Tailbar leaves system DNS under macOS/Tailscale control; MagicDNS
  `100.100.100.100` remains reachable through the tailnet route and tailnet
  domains never enter Xray TUN. Xray's `dns`/FakeDNS configuration only
  handles queries that enter the TUN (port 53 routing rule). The legacy
  INCY/exit-node `State:/Network/Service/app.tailbar.exit-dns/DNS` override is
  removed in Xray mode and continues to work unchanged in legacy INCY mode.
- **Happ/INCY simultaneous TUN**: Xray outer has priority. While Xray is
  enabled the watchdog logs a rate-limited conflict, removes Happ/INCY public
  prefix routes (and INCY/Happ default routes on their utuns) so Xray can
  install its protected routes, and restores client routes when Xray is
  stopped if the client TUN is still present. Automatic Wi-Fi repair is
  suppressed while an Xray TUN is active (it counts as an active client
  tunnel in `SleepWake`/`NetworkHealth`).
- **Legacy behavior**: when the state file is absent or `enabled:false`/`
  disabled`, the watchdog runs the previous direct/Happ/INCY branch unchanged.

## Root-owned coordination files

All files live in `/Library/Application Support/Tailbar/xray/` (directory
`0700 root:wheel`, files `0600 root:wheel`, written atomically with
`openat`/`renameat`/`O_NOFOLLOW` by `XrayConfigStore`):

`state.json` (helper-owned, `/Library/Application Support/Tailbar/xray/state.json`):

```json
{
  "version": 1,
  "enabled": true,
  "state": "running",
  "configId": "profile-1",
  "pid": 1234,
  "updatedAt": 1700000000,
  "helperPid": 100,
  "failClosed": true,
  "tun": {
    "name": "utun8",
    "gateways": ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
    "ipv4Gateways": ["172.19.0.1/30"],
    "ipv6Gateways": ["fdfe:dcba:9876::1/126"],
    "autoSystemRoutingTable": ["0.0.0.0/0", "::/0"],
    "autoOutboundsInterface": "auto",
    "tailnetCIDRs": ["100.64.0.0/10", "fd7a:115c:a1e0::/48"],
    "tunInboundPresent": true,
    "serverHosts": ["proxy.example.com"],
    "serverIPs": ["203.0.113.5"]
  }
}
```

- `enabled` is `true` from a validated `start` (including `starting`/`failed`)
  until explicit `stop` or helper shutdown. `state` mirrors supervisor state.
- `tun` is parsed from the active config: TUN inbound gateway/name/routes,
  `tailnet-direct` CIDRs from routing rules, and outbound server hosts plus
  resolved IP literals for the fail-closed allow rule.
- `routes-ready.json` (watchdog-owned heartbeat):
  `{"version":1,"xrayInterface":"utun8","updatedAt":<unix>}`; refreshed every
  watchdog tick while the Xray chain is healthy, removed on failure/stop/wake/
  cleanup. Its absence or staleness (>10 s) is visible as `routesReady:false`
  and tells `tailscaled-wrapper.sh` to leave Xray route mode.
- `pf-rules.conf`, `pf.token`: generated fail-closed pf rules and the pf
  `-E` reference token used for balanced enable/disable.
- `stale-state.json`: temporary copy of a stale enabled state found at helper
  startup so the watchdog can clean leftover routes, then removed.

## Fail-closed mechanism

While Xray is enabled (from a validated `start` until explicit `stop` or
helper shutdown), `XrayNetworkGuard` in `TailbarHelper` keeps a pf anchor
`com.apple/tailbar-xray-failclosed` active (nested under macOS's default
`/etc/pf.conf` `anchor "com.apple/*"`). It is loaded on `start`, transitions to
`failed`/restart/unexpected exit keep it active, and it is flushed/released on
explicit `stop()`, config-write failure, helper `SIGTERM`/`SIGINT`/`SIGHUP`
shutdown and helper startup emergency cleanup. The anchor is re-checked every
2 s and reloaded if flushed or if pf was disabled; endpoint/DNS inputs refresh
every 30 s (5 s while unresolved).

Rules (`pf-rules.conf`):

- `pass out quick on lo0 all` — loopback and helper Unix socket control always
  work.
- `pass out quick on utun* all` — traffic entering Xray TUN or Tailscale utun
  is allowed; the TUN stacks still have to exit physically below.
- DHCPv4 (`68 -> 67`), DHCPv6 (`546 -> 547`), private/LAN IPv4
  (`10/8`, `172.16/12`, `192.168/16`, `169.254/16`, multicast, broadcast) and
  IPv6 link-local/ULA/multicast (`fc00::/7`, `fe80::/10`, `ff00::/8`) are
  allowed so the UI/local network/DHCP keep working and the user can disable
  Xray.
- Discovered system DNS resolvers (`scutil --dns`) on TCP/UDP port 53 are
  allowed for resolver/Xray bootstrap only.
- Resolved Xray outbound server IPs are allowed on all protocols/ports, so
  Xray itself can establish/re-establish its proxy connection while fail-closed
  is active.
- `block drop out quick all` drops every other direct physical egress.

Because blocking is in pf, DHCP/configd/tailscaled route changes cannot
re-open direct leakage. Before the TUN is up (`starting`/`failed`/restarting/
TUN missing) there is no working TUN route and the direct internet is dropped.
When Xray TUN comes up, traffic routes into the TUN (allowed), while direct
physical traffic of apps/tailscaled remains blocked. No route-based blackhole
is used because Xray's own startup adds the same protected prefixes and would
otherwise fail with EEXIST and never recover.

Cleanup matrix:

| Event | Firewall | Routes/marker | State |
| --- | --- | --- | --- |
| `start` (validated) | engage pf anchor with new server/DNS allow list before launch | watchdog removes legacy routes; marker absent until healthy | `enabled:true, state:starting` |
| unexpected exit / restart | stays engaged; endpoint/DNS rules refreshed | watchdog cleans Xray/exit routes, restores physical default, removes marker | `state:failed` → `starting` → `running` |
| profile switch (`start` while active) | stays engaged (brief overlap while old xray stops) | routes rebuilt for new config | new config params written |
| explicit `stop()` | flush anchor, release token | watchdog cleanup next tick; marker removed immediately | `enabled:false, state:disabled` (file kept for diagnostics) |
| helper shutdown (SIGTERM/INT/HUP) | flush anchor, release token | watchdog TERM trap cleanup; marker removed | state/marker/rules/token removed |
| sleep/wake | anchor stays engaged | watchdog wake cleanup restores physical default, removes stale marker, holds 5 s then rebuilds Xray routes when uplink is live | state unchanged |
| helper crash/restart | startup emergency cleanup flushes stale anchor/token, kills matching stale xray pid, writes `stale-state.json` | watchdog startup cleans stale Xray routes/restores physical default, removes marker | stale state removed |

## XraySupervisor lifecycle

`Sources/Helper/XraySupervisor.swift` runs on the helper's main run loop:

1. `start` structurally validates the config (top-level object, non-empty
   `inbounds`/`outbounds` arrays with protocol names). It forces
   `log.access="none"`, `log.error=""` and default `loglevel="warning"` so Xray
   logs go only to the helper-captured log file with no access log/secrets.
   It parses TUN/network parameters and resolves outbound server hosts.
2. It writes a 0600 validation temp file inside the config directory and runs
   `xray run -test -c <temp>` with a 10 s timeout. The temp file is always
   removed. On failure no running instance, state file or firewall is touched
   and a clear `validationFailed` error is returned.
3. Only after validation succeeds does it atomically replace the active config
   at `/Library/Application Support/Tailbar/xray/config.json` (directory
   `0700 root:wheel`, file `0600 root:wheel`, created via `openat`/`renameat`
   with `O_NOFOLLOW` and symlink checks on every directory component).
4. It writes `state.json` (`starting`, `enabled:true`), engages the
   fail-closed pf anchor via `XrayNetworkGuard`, then launches
   `xray run -c /Library/Application Support/Tailbar/xray/config.json` as root
   with stdout/stderr appended to `/var/log/tailbar-xray.log`.
5. `stop` sends SIGTERM, waits up to 5 s, then SIGKILL, clears the watchdog,
   removes `config.json` and temporary files, writes `state.json`
   `enabled:false/disabled`, removes `routes-ready.json` and flushes/releases
   the pf anchor, returning to `disabled`.
6. If Xray exits unexpectedly, state becomes `failed` with `lastError` naming
   the exit status, the guard stays engaged (no direct leak), and the watchdog
   retries with exponential backoff (1, 2, 4, …, capped at 60 s) until an
   explicit `stop` or a new successful `start`. Backoff resets after a run of
   30 s or a fresh start. The helper tick calls the network guard every 0.5 s
   for TUN detection, endpoint/DNS refresh and pf verification.
7. Helper `SIGTERM`/`SIGINT`/`SIGHUP` shutdown stops the bash workers first so
   the watchdog removes routes while fail-closed is still active, stops Xray,
   removes config/state/marker/pf rules/token, releases the pf anchor and
   removes the IPC socket path.

Existing shell workers (`tailscaled-wrapper.sh`, `tailscale-watchdog.sh`) keep
their `ManagedChild` supervision and log paths unchanged. The wrapper now also
restarts `tailscaled` once (debounced, max 3 per 120 s) when the Xray
routes-ready mode changes. The helper's single LaunchDaemon still owns all
child processes.

## Logs

- `/var/log/tailbar-xray.log` — helper IPC, supervisor lifecycle, guard state
  transitions, pf/anchor errors, stale cleanup.
- `/var/log/tailbar-route-watchdog.log` — watchdog wake/route/conflict logs,
  Xray default/prefix/scoped route changes, marker updates.
- `/var/log/tailbar-tailscaled.log` — wrapper/proxy/Xray route-mode restarts
  and tailscaled output.

For local development/testing only, the helper honors `TAILBAR_HELPER_SOCKET`,
`TAILBAR_XRAY_BIN`, `TAILBAR_XRAY_CONFIG_DIR`, `TAILBAR_XRAY_LOG`,
`TAILBAR_ALLOWED_UID` and `TAILBAR_HELPER_SKIP_WORKERS=1`. The shell scripts
honor `TAILBAR_XRAY_STATE_DIR` for the state/marker directory. Production
launchd sets none of these; paths are fixed as documented above.

## Known limitations

- IPv4 exit-node routing follows the existing Tailbar model; IPv6 exit-node
  `::/1`/`8000::/1` redirection is not added by the watchdog (Xray's IPv6
  protected prefixes stay on Xray TUN unless tailscaled installs more-specific
  routes).
- Fail-closed allows system DNS resolvers and private/LAN destinations by
  design; it blocks public direct internet traffic, not local network access.
- The pf anchor relies on the stock macOS `/etc/pf.conf` wildcard
  `anchor "com.apple/*"`. If a user replaces the main pf ruleset without that
  anchor point, the guard logs pf load/verification errors and cannot enforce
  the anchor until pf.conf is restored.
- Xray endpoint allow rules use IP literals resolved from the profile's
  outbound server hostnames; DNS changes are picked up by the 30 s refresh
  (or 5 s while no IP is known).
- Imported TUN configs with a custom gateway are supported by the helper and
  watchdog via `state.json`; the app-side sleep/repair heuristic detects the
  default `172.19.0.0/30` and default IPv6 gateway addresses.
- GeoIP/Geosite datasets are pinned and installed next to `xray`; periodic
  geodata updates remain a future task.

## Live verification still required (root/sudo, real network)

Unit/self-tests cover pure state parsing, TUN detection, pf rule generation,
fail-closed policy transitions, route/cleanup plans and Swift compilation;
they never modify routes or pf. On a Mac with sudo, verify live:

1. iPhone hotspot with provider whitelist restrictions: Xray TUN mode carries
   internet; Tailscale connects through Xray TUN; tailnet `tailscale ping`
   works.
2. Normal Wi-Fi with Xray off: legacy direct mode, INCY/Happ modes and
   exit-node `/1` routes behave exactly as before (1:1 regression check).
3. Tailscale exit node enabled while Xray active: public IPv4 goes through
   exit node; tailscaled underlay stays connected through Xray TUN (no loop);
   turning exit node off restores Xray default/protected-prefix routing.
4. Kill/crash Xray while enabled: direct internet is blocked (fail-closed),
   helper retries with backoff, recovery unblocks through Xray TUN; check
   `pfctl -a com.apple/tailbar-xray-failclosed -s rules`, `pfctl -s info`.
5. Explicit `stop()` and app quit: pf anchor/token flushed, Xray routes
   removed, physical default restored, internet returns; helper SIGTERM
   cleans everything.
6. Sleep/wake while Xray enabled: watchdog resets Xray route state after wake,
   re-applies after uplink returns, no restart storm, fail-closed stays on
   during reconfiguration.
7. Happ/INCY TUN simultaneously with Xray: conflict logged, Xray outer wins,
   and legacy behavior returns after Xray stop.
8. Stale helper crash (`kill -9`): restart cleans stale state/anchor/routes,
   no orphan xray process or permanent block.
