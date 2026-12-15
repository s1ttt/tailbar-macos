# Xray integration architecture

Tailbar embeds Xray-core v26.11.9 (MPL-2.0) as the outer tunnel: Xray TUN is
the underlay, and Tailscale runs on top of it. This document covers the PR2
infrastructure only: the embedded binary, helper IPC, `XraySupervisor`, and the
app-side client. Routing, DNS, TUN ownership, fail-closed firewall/route
handling and Tailscale reconnection are handled separately in PR4; the UI hookup
is also not part of this layer.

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
  chooses the binary path, config path, log path and temp paths itself.

Request:

```json
{"version":1,"id":"<request-id>","action":"start","configId":"<optional-id>","config":{"inbounds":[],"outbounds":[]}}
```

Actions:

| Action | Extra fields | Result |
| --- | --- | --- |
| `start` | `config` (JSON object), optional `configId` (≤128 chars, no control chars) | Validates, persists and starts Xray; returns `status` |
| `stop` | none | SIGTERM (up to 5 s), SIGKILL if needed; disables supervision, removes config, returns `status` |
| `status` | none | Returns current `status` |

Response:

```json
{"version":1,"id":"<request-id>","ok":true,"status":{"state":"running","pid":1234,"uptimeSeconds":5,"configId":"profile-1"}}
```

Errors use `ok:false` with `errorCode` one of `invalidRequest`,
`unsupportedVersion`, `unauthorized`, `validationFailed`, `startFailed`,
`stopFailed`, `internalError`, plus a human-readable `error`.

Status states: `disabled`, `starting`, `running`, `failed`. `lastError` is set
on failures; `uptimeSeconds` and `pid` are present while running; `configId`
is returned whenever the client supplied one for the active config.

App-side client: `Sources/XrayHelperClient.swift` (`XrayHelperClient`) provides
`start(config:configId:)`, `stop()` and `status()` with connect/read/write
timeouts and typed `XrayHelperClientError` errors (including can't-connect when
the socket is missing or refused). Shared wire types live in
`Sources/XrayHelperProtocol.swift`.

## XraySupervisor lifecycle

`Sources/Helper/XraySupervisor.swift` runs on the helper's main run loop:

1. `start` structurally validates the config (top-level object, non-empty
   `inbounds`/`outbounds` arrays with protocol names). It then forces
   `log.access="none"`, `log.error=""` and default `loglevel="warning"` so Xray
   logs go only to the helper-captured log file with no access log/secrets.
2. It writes a 0600 validation temp file inside the config directory and runs
   `xray run -test -c <temp>` with a 10 s timeout. The temp file is always
   removed. On failure no running instance is touched and a clear
   `validationFailed` error is returned.
3. Only after validation succeeds does it atomically replace the active config
   at `/Library/Application Support/Tailbar/xray/config.json` (directory
   `0700 root:wheel`, file `0600 root:wheel`, created via `openat`/`renameat`
   with `O_NOFOLLOW` and symlink checks on every directory component).
4. It launches `xray run -c /Library/Application Support/Tailbar/xray/config.json`
   as root with stdout/stderr appended to `/var/log/tailbar-xray.log`.
5. `stop` sends SIGTERM, waits up to 5 s, then SIGKILL, clears the watchdog,
   removes `config.json` and temporary files, and returns to `disabled`.
6. If Xray exits unexpectedly, state becomes `failed` with `lastError` naming
   the exit status, and the watchdog retries with exponential backoff
   (1, 2, 4, …, capped at 60 s) until an explicit `stop` or a new successful
   `start`. Backoff resets after a run of 30 s or a fresh start.
7. Helper `SIGTERM`/`SIGINT`/`SIGHUP` shutdown stops Xray, removes config/temp
   files, closes the IPC socket and removes the socket path.

Existing shell workers (`tailscaled-wrapper.sh`, `tailscale-watchdog.sh`) keep
their `ManagedChild` supervision and log paths unchanged. The helper's single
LaunchDaemon still owns all child processes.

For local development/testing only, the helper honors `TAILBAR_HELPER_SOCKET`,
`TAILBAR_XRAY_BIN`, `TAILBAR_XRAY_CONFIG_DIR`, `TAILBAR_XRAY_LOG`,
`TAILBAR_ALLOWED_UID` and `TAILBAR_HELPER_SKIP_WORKERS=1`. Production launchd
sets none of these; paths are fixed as documented above.

## Left for PR4

- TUN interface creation/ownership, route and DNS configuration for the
  Xray→Tailscale layering, and avoiding conflicts with Tailscale routes.
- Fail-closed enforcement on `failed`/restart/stop: blocking internet traffic
  (firewall/routes) until Xray recovers or the user picks another config.
- Ordering with Tailscale/tailscaled start, sleep/wake and network repair, plus
  integrating the client with UI controls.
- GeoIP/Geosite datasets are pinned and installed next to `xray`; periodic
  geodata updates remain a future task.
