# Networking model and limitations

Tailbar talks only to a Homebrew `tailscaled` through the pinned local
socket. The app can start or stop Tailscale, select an exit node, and display
status. Its sleep and repair features may also stop and restore Tailscale and
restart Wi-Fi (see below). It does not implement VLESS, Trojan, SOCKS, a TUN interface, or routing
itself. Those functions belong to separately installed software.

## Three modes

| Mode | Bootstrap path | What the app does |
| --- | --- | --- |
| Ordinary network (direct Wi-Fi / Ethernet) | Direct `tailscaled` access; route helper adds IPv4 `/1` routes when an exit node is selected | Connects without a local proxy and routes exit-node traffic reliably without official Tailscale.app. |
| INCY/Happ local listener | Optional wrapper sets `HTTP_PROXY`/`HTTPS_PROXY` for `tailscaled` on startup | Shows listener status. The wrapper chooses 10808, 10809, then 10820. |
| INCY TUN + exit node | INCY supplies the underlay; route helper adds IPv4 `/1` routes through Tailscale | Displays Tailscale and exit-node state. |

The dot in the menu bar reports **process/listener state**, not successful
end-to-end traffic. Amber means an INCY/Happ app is running without a detected
listener; green means a TCP listener responded locally. A background listener
may exist even when neither GUI is open. The permanent green Dock dot is only
an identity mark.

## Why the route helper exists (direct Wi-Fi and INCY TUN exit nodes)

On macOS, Homebrew `tailscaled` uses a BSD userspace router that cannot
reliably replace an existing IPv4 `default` route (whether owned by Wi-Fi/Ethernet
or by INCY TUN) and can delete the physical default route when clearing an exit
node. When a Tailscale exit node is active and either a live physical uplink
(direct Wi-Fi/Ethernet, no Happ/INCY TUN) or INCY TUN (`198.18.0.2`) is
present, the helper adds `0.0.0.0/1` and `128.0.0.0/1` via Tailscale. On direct
Wi-Fi/Ethernet, keeping the physical `default` route intact ensures
`tailscaled`'s `IP_BOUND_IF` underlay sockets leave via `en0`/Ethernet with no
routing loop, while all other IPv4 traffic uses the exit node. When the exit
node is turned off, the helper removes its `/1` routes and immediately restores
the physical `default` route (via `scutil`/saved gateway) if `tailscaled`
deleted it.

This behavior is **IPv4 only**. It does not establish IPv6 or DNS routing,
prevent leaks, guarantee a working exit node, or act as a kill switch. It also
depends on INCY preserving specific underlay routes to its own server/DNS.
Different INCY versions or other VPN clients may behave differently. An
abrupt crash can leave the helper's routes behind because route ownership is
kept in memory; check `netstat -rn -f inet` before repairing routes manually.

## Sleep and wake

With INCY or Happ set to keep the VPN on while the Mac sleeps, a running
Tailscale does not survive a lid close on its own. While Wi-Fi is down the
client can lose the host route to its own server; after wake that traffic
follows the exit node's `0/1` and `128.0/1` routes (installed by `tailscaled`
itself, or by the route helper) into Tailscale, whose underlay is the client
itself. The result is a loop that previously needed every app quit and Wi-Fi
toggled.

Tailbar now repeats that manual fix automatically (**Settings → Sleep
and wake**, on by default):

1. Before sleep, if Tailscale is connected, the app runs `tailscale down` and
   holds sleep for a few seconds until the `/1` routes are gone. INCY/Happ are
   left running.
2. After a full wake, it waits for a Wi-Fi/Ethernet default route with no time
   limit (a phone hotspot may need joining by hand; the menu says so), then
   up to 45 s for the INCY TUN or local proxy that existed before sleep.
   Connecting by hand meanwhile cancels the automatic reconnect.
3. It runs `tailscale up`. `down` keeps preferences, so the exit node is kept;
   if a plain `up` fails it falls back to `up --reset` and restores
   preferences as the Connect button does.
4. It waits for `Running` and, with an exit node selected, a `tailscale ping`
   to it. If either fails, it cycles once more and then notifies you.

The same cycle is available at any time as **Reconnect Tailscale** in the menu
bar menu and in Settings. If you quit the app or it is not running during
sleep, nothing is stopped or restarted. The route helper also detects a wake
on its own (a long gap between its 3-second polls): it drops its `/1` routes
at once and waits 20 s before adding them again.

## Network health and repair

Sleep is not the only way to end up with Wi-Fi connected but no internet.
Moving from a phone hotspot to home Wi-Fi, quitting INCY/Happ, or turning an
exit node off can leave the Mac with:

- no unscoped default route, although Wi-Fi has a gateway (both clients and
  Tailscale's exit-node teardown remove the shared `/0`);
- a default or `/1` route into a tunnel interface that has lost its address;
- DNS still pointing at INCY's `198.18.x` resolver after INCY stopped, or at
  Tailscale's `100.100.100.100` after Tailscale stopped;
- routes and DNS that look fine while nothing answers: the exit node is stuck,
  or the path is broken in a way local checks cannot see.

Every 20 s, and 5 s after INCY/Happ start or quit, the app checks routes and
DNS locally. At most once a minute it also checks internet reachability with
an HTTP request to `http://captive.apple.com/hotspot-detect.html`, the URL
macOS itself uses. Any HTTP answer counts as reachable, a captive portal
included. If the internet check fails while an exit node is selected, it pings
the exit node over the tailnet.

A problem has to show up on two checks at least 20 s apart. Then the app
repairs it (**Settings → Detect and repair a broken network automatically**,
on by default):

- **Only the exit node is stuck:** the Reconnect Tailscale cycle (never toggles
  Wi-Fi).
- **Broken local routes or DNS with no active INCY/Happ tunnel:** stop
  Tailscale, turn Wi-Fi off and on (only when Wi-Fi is the uplink), wait for
  Wi-Fi and INCY/Happ, then restore Tailscale with the same exit node.
- **Transient `captive.apple.com` timeout (`.noInternet`) or a conflicting
  second Tailscale client:** shown as a warning only — automatic repair never
  restarts Wi-Fi while INCY/Happ is active or on a transient probe timeout, so
  whitelisted mobile links and phone hotspots are not torn down. Use **Repair
  Network** in the menu bar menu, Settings, or Diagnostics to run a full manual
  repair on demand.

There are at most two automatic attempts, two minutes apart. After that the
app posts one "Network still broken" notification and waits until the network
is healthy again. **Repair Network** in the menu bar menu, Settings, and
Diagnostics runs the full repair on demand, without those limits. The current
verdict appears in Diagnostics and, when there is a problem, in the menu,
where clicking it starts a repair.

The app cannot change routes itself. With the installed Tailbar helper running, a missing default route is also
restored within about 3 s, as root, from the Wi-Fi gateway, before the app
would restart Wi-Fi.

## Why the wrapper is separate

`tailscaled` reads `HTTP_PROXY` and `HTTPS_PROXY` when it starts. The wrapper
polls local listener ports, launches the child daemon with proxy variables
when one is available, and starts it without those variables otherwise. Proxy
transitions are debounced (~10 s on appearance, ~20 s on disappearance) so
brief Happ/INCY reconnects on mobile networks do not trigger a restart storm.
By default (`TAILBAR_FOLLOW_APP=1`), the wrapper also ties `tailscaled`'s
lifetime to the `Tailbar` app: quitting Tailbar disconnects Tailscale and
stops `tailscaled` so no background daemon lingers. Set `TAILBAR_FOLLOW_APP=0`
for headless operation. The app's own port indicator does not configure a plain Homebrew service;
install Tailbar with its single helper via `install.sh` or `install-release.sh`
if your network requires routing/DNS supervision.

These ports are treated as HTTP CONNECT listeners. A port scan cannot verify
CONNECT, credentials, TLS, or the subscription server. Some networks still
need INCY in TUN mode.

The wrapper and route/DNS watchdog are now two tested shell workers embedded
inside Tailbar.app and started by one root supervisor executable,
`TailbarHelper`. The installers copy the helper, workers and embedded `xray`
binary (Xray-core v26.11.9, MPL-2.0) into
`/Library/PrivilegedHelperTools/app.tailbar.helper/` and install one LaunchDaemon
`app.tailbar.helperd`, which gives macOS one background helper item instead of
the old two shell-script document icons. The helper appends the workers' output
to `/var/log/tailbar-tailscaled.log` and
`/var/log/tailbar-route-watchdog.log`, restarts a child if it exits
unexpectedly, and forwards `SIGTERM`/launchd unload so the wrapper stops
`tailscaled` and the watchdog removes its `/1` routes, Happ redirects, scoped
routes, endpoint routes and exit DNS override. This is the single uniform
mechanism for every build; it does not use `SMAppService` or require a
Developer ID signature.

The helper also exposes a narrow root-owned Unix socket at
`/var/run/tailbar-helper.sock` for JSON-lines `start`/`stop`/`status` control
of Xray; see [XRAY.md](XRAY.md). TUN/route/DNS/fail-closed enforcement for the
Xray→Tailscale layering is not yet implemented.

## Read-only checks

```sh
/opt/homebrew/opt/tailscale/bin/tailscale --socket=/var/run/tailscaled.socket status
netstat -rn -f inet
route -n get 203.0.113.1
bash diagnose-network.sh
```

`203.0.113.1` is a documentation-only test address. Route lookup shows the
chosen interface, not packet delivery or a public IP. The diagnostic output
may include real account, device, and IP data: redact it before sharing.

For the official exit-node feature, see
[Tailscale's documentation](https://tailscale.com/docs/features/exit-nodes).
