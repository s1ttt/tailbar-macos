# Installation and removal

This release targets **Apple Silicon macOS 15+**. It is a frontend for the
Homebrew CLI daemon, not a replacement for the official Tailscale GUI app.
The pinned CLI and socket paths are `/opt/homebrew/opt/tailscale/bin/tailscale`
and `/var/run/tailscaled.socket`.

## Single embedded background helper

Tailbar.app embeds **one** root helper, its launchd plist template and both
tested shell workers:

- `Contents/Library/HelperTools/TailbarHelper` — small supervisor executable.
- `Contents/Resources/Helper/app.tailbar.helperd.plist` — template copied by
  the installer to `/Library/LaunchDaemons/app.tailbar.helperd.plist`.
- `Contents/Resources/Helper/tailscaled-wrapper.sh` — existing tested
  tailscaled supervision/proxy logic.
- `Contents/Resources/Helper/tailscale-watchdog.sh` — existing tested
  route/DNS watchdog logic.
- `Contents/Library/HelperTools/xray`, `geoip.dat` and `geosite.dat` — pinned
  Xray-core v26.11.9 binary and geodata, installed alongside the helper; the
  MPL-2.0 license is at `Contents/Resources/Licenses/Xray-LICENSE`.

The installers copy the helper binary and workers to a root-owned directory
`/Library/PrivilegedHelperTools/app.tailbar.helper/` and register **one**
LaunchDaemon, `app.tailbar.helperd`. `TailbarHelper` runs both shell scripts as
child processes, keeps their logs at the existing paths
(`/var/log/tailbar-tailscaled.log` and `/var/log/tailbar-route-watchdog.log`),
restarts a child if it exits unexpectedly, and forwards `SIGTERM`/unload so the
wrapper stops/disconnects tailscaled cleanly and the watchdog removes its
routes, scoped default and exit-DNS override. macOS therefore shows **one
Tailbar helper background item** in **System Settings → General → Login Items &
Extensions → Allow in Background** instead of the old two `.sh` document icons.
There is no `SMAppService`/Developer ID registration branch: the same single
LaunchDaemon is used for every build. The app UI cannot install root helpers
by itself; the installer asks for `sudo` once to install/update it. New install
scripts never recreate the old two LaunchDaemons or `/usr/local/libexec/tailbar`
scripts.

## Quick install from GitHub Releases

The simplest way to install or upgrade on Apple Silicon macOS 15+:

```sh
curl -fsSL https://raw.githubusercontent.com/s1ttt/tailbar-macos/main/install-release.sh | bash
```

The script downloads `Tailbar.app`, verifies its SHA-256 and code-signature
integrity, installs it in `/Applications`, removes/migrates legacy root LaunchDaemons,
old `/usr/local/libexec/tailbar` scripts, and any previous helper (with `sudo`),
then copies the embedded helper, `xray` binary and geodata into
`/Library/PrivilegedHelperTools/app.tailbar.helper/`, installs and starts the
single `app.tailbar.helperd` LaunchDaemon, and launches Tailbar. The old
`--with-services` flag is accepted for compatibility but is a deprecated no-op:
the helper is embedded in the app and installed by this script.

## In-app updates

**Important one-time install from v0.10.2–v0.10.5:** older helpers cannot
install v0.12.1 in-app. The v0.10.2/v0.10.3 helper rejects its freshly
extracted `Tailbar.app` with `Downloaded Tailbar.app ... is not owned by root`
(`ditto` kept the non-root CI uid stored in the release ZIP). The
v0.10.4/v0.10.5 helper rejects the existing manual-install app bundle with
`Existing Tailbar.app at /Applications/Tailbar.app is not owned by root
(changes rolled back)`, because `install-release.sh`/`install.sh` create
`/Applications/Tailbar.app` owned by the console user (only helper files and
the plist are installed as root). Install v0.12.1 once manually with the
one-line `install-release.sh` command above (or `./install-release.sh
--version 0.12.1` / `./install.sh` from a source checkout). After that single
manual install, future in-app updates work normally from Settings for both
user-owned (manual install) and root-owned (in-app update) app bundles. For
v0.10.4/v0.10.5 only, an alternative is to run
`sudo chown -R root:wheel /Applications/Tailbar.app` first so the old helper
can install v0.12.1 in-app; the one-time manual v0.12.1 install is recommended.

From v0.10.1 onward, open **Settings → Tailbar updates** in the app:

- **Check for updates** fetches the latest release metadata for
  `s1ttt/tailbar-macos` from the GitHub Releases API and compares it with the
  installed app version.
- **Update to vX.Y.Z** hands the update to the existing root helper. The helper
  downloads `Tailbar-vX.Y.Z-macos-arm64.zip` (capped at 200 MB) and its
  `.sha256` (capped at 1 MB) over HTTPS with bounded redirects, validates both
  property lists with `plutil -lint`, verifies the SHA-256 checksum,
  `codesign --verify --deep --strict`, expected identifiers
  (`app.tailbar.menubar`, `app.tailbar.helper`, `app.tailbar.xray`) and
  consistent Developer ID TeamIdentifier/Authority when present. After
  `ditto` extraction it recursively preflights the extracted tree with `lstat`
  without following symlinks (rejecting symlinks/special files before changing
  ownership) and normalizes regular files/directories to `root:wheel`
  (uid 0, gid 0), preserving contents and executable/permission bits; the
  `ditto`-staged app and helper backups are normalized as well. It installs
  the new `Tailbar.app` plus all regular files from
  `Contents/Library/HelperTools/**` and `Contents/Resources/Helper/**`
  (plist template to `/Library/LaunchDaemons/app.tailbar.helperd.plist`; core
  files remain mandatory), restarts the helper and relaunches the app. No
  Terminal, manual unzip or administrator password prompt is needed.
- **Installer safety and rollback:** staging uses a private root-only `work-*`
  directory; existing app/helper paths are checked with `lstat` (not symlinks),
  backups are timestamp+random and app replacement uses atomic renames. Before
  changing installed files the helper writes a transaction journal with
  target version, work directory, app backup path, helper backups and phase.
  Normal install failures roll back changes and report rollback errors; if the
  helper crashes/restarts mid-update it rolls back interrupted phases from the
  journal, or for `.restarting-helper` verifies the new app version and helper
  files before finalizing `.installed` (otherwise rolls back and reports
  failure). Rollback errors are logged in status; incomplete rollbacks retain
  the journal/backups under `/Library/Application Support/Tailbar/update/` for
  manual recovery. The previous app is kept at
  `/Applications/Tailbar.app.backup-update-<timestamp>-<shortid>`; only the two
  newest in-app `backup-update-*` bundles are retained, while installer backups
  (`/Applications/Tailbar.app.backup-<timestamp>`) are left alone. Stale
  `work-*` directories are cleaned on helper start/update start.
- **Restart and plist behavior:** the old helper persists `.restarting-helper`
  before shutdown and the new helper reports `.installed` only once it is up;
  the app waits for that confirmation. If the LaunchDaemon plist content
  changed, an ephemeral one-shot launchd job boots the old job out, bootstraps
  the updated plist and removes its own job/plist; unchanged plists use the
  normal KeepAlive helper restart. The app adopts in-progress updates on
  launch/refresh and polls up to 30 minutes.
- **Relaunch and stale-app recovery:** before terminating for an update the app
  clears the SwiftUI sheet and ends any attached AppKit sheets/modal session so
  AppKit does not abort termination. A detached shell watcher receives the old
  app PID and polls `kill -0` every 0.1 s for up to 10 s (SIGTERM at 3 s,
  SIGKILL at 5 s if still alive), then opens `/Applications/Tailbar.app` once
  the old PID is gone (`open -n` only as a fallback). On helper startup with a
  persisted `.installed` status matching the installed app version, the helper
  waits a short grace period and then terminates only stale Tailbar.app GUI
  processes (started before the status install timestamp or running from a
  different/backup bundle path; helper, xray, shell and its own PID are
  ignored), and opens the new app in the console user's GUI session with
  `/bin/launchctl asuser <uid> /usr/bin/open -a /Applications/Tailbar.app`. The
  recovery is idempotent, logs its actions, does not mark the update failed if
  no console user is available, and does nothing when no stale process exists
  or the current app is already running. This lets an update from v0.10.2 or
  v0.10.3 finish automatically once the new helper starts.
- **Existing app ownership check:** the existing `/Applications/Tailbar.app`
  may be owned by the console user (as created by `install-release.sh` /
  `install.sh`) as long as it is a real directory at the expected absolute
  `Tailbar.app` path — symlinks, regular/special files and missing paths are
  rejected. The root helper can move the user-owned bundle to a
  `Tailbar.app.backup-update-*` backup, install the root-owned staged app, and
  restore the old app by rename on rollback. Extracted, staged, helper file,
  work-directory, plist, status and journal checks remain strictly root-owned.
- **Stale failed status cleanup:** a persisted `.failed` status whose target is
  older than or equal to the installed app version (for example the old v0.10.3
  ownership failure left after a manual v0.10.4 install) is ignored by the app
  on refresh and reset to `.idle` (target/message/error cleared, `updatedAt`
  refreshed) and persisted durably by the helper on startup, logging
  `update: cleared stale failed status for vX (installed vY)`. Failed statuses
  for a newer target or without a valid target version are still shown; a
  retained recovery journal (incomplete rollback) blocks cleanup so journals and
  backups are preserved.
- **Release notes** opens the GitHub release page.

Tailscale reconnects briefly while the helper restarts; an active Xray tunnel
restarts automatically when **Auto-connect** is enabled, including when the
helper is briefly unavailable at launch (pending retry is cleared by manual
off or disabling Auto-connect). **Code signatures are an integrity check, not
publisher authentication for ad-hoc releases:** the pinned
`s1ttt/tailbar-macos` GitHub repository over HTTPS and the release `.sha256`
file are the trust anchor; Apple publisher authentication requires Developer ID
signing and notarization. The one-line installer below remains available for a
fresh install or recovery.

## Install the ordinary setup (manual)

1. Install [Homebrew](https://brew.sh/) and Xcode Command Line Tools if needed.
2. Install the Homebrew `tailscale` formula (the installed helper starts and
   supervises `tailscaled`; do not also start the old Homebrew service):

   ```sh
   brew install tailscale
   ```

   A separate official Tailscale GUI installation can coexist on disk, but it
   is a **different client**. Avoid running both VPN connections at once while
   diagnosing routes.

3. Download `Tailbar-v0.12.1-macos-arm64.zip` and `SHA256SUMS.txt` (or `.zip.sha256`)
   from [Releases](https://github.com/s1ttt/tailbar-macos/releases).
   In Terminal, from the download directory:

   ```sh
   shasum -a 256 -c Tailbar-v0.12.1-macos-arm64.zip.sha256
   unzip Tailbar-v0.12.1-macos-arm64.zip
   ```

4. Run the one-line installer above, or from a source checkout run
   `./install.sh`. Installing only the app bundle into `/Applications` is not
   enough: the single root helper `app.tailbar.helperd` must be installed by
   the installer (it asks for `sudo`). Open **Settings → Background helper** or
   **Diagnostics** to inspect status:
   - `Enabled` — `app.tailbar.helperd` is installed and running;
   - `Installed, not running` — launchd reports the helper is not active;
     reinstall or check Login Items & Extensions → Allow in Background;
   - `Not installed` — run `install.sh` or `install-release.sh`;
   - `Error` — shows the diagnostic message.

   Then open the full window (choose **Open Tailbar**) and complete the
   Tailscale sign-in flow in your browser.

This community binary is ad-hoc signed and **not notarized** unless built and
released with a Developer ID identity. Ad-hoc signing confirms bundle integrity
only; it does not prove who published the app. For in-app updates the trust
anchor is the pinned GitHub repository and release SHA-256 over HTTPS; Apple
publisher authentication requires Developer ID signing/notarization. If
Gatekeeper blocks it, inspect the downloaded file and use
[Apple's documented Open Anyway procedure](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac).
Do not grant VPN or root permissions to an unexpected app. The helper installer
copies only Tailbar's embedded helper and workers into a root-owned directory
and installs one LaunchDaemon (`app.tailbar.helperd`).

## Build instead of using the download

```sh
./build.sh
./Tailbar.app/Contents/MacOS/Tailbar --self-test   # 710 passing checks in v0.12.1
codesign --verify --deep --strict Tailbar.app
./install.sh
```

`build.sh` compiles the app and `TailbarHelper`, embeds the two shell scripts
and the `app.tailbar.helperd.plist` template under `Contents/Resources/Helper/`,
fetches the pinned Xray-core v26.11.9 archive with `scripts/fetch-xray.sh`
(SHA-256 verified, cached in `.build/xray/`), embeds `xray`, `geoip.dat`,
`geosite.dat` and the Xray license under `Contents/Library/HelperTools/` /
`Contents/Resources/Licenses/`, and signs the helper and Xray before signing
the app. By default it uses ad-hoc signing (`-`): this is an integrity check
with no publisher authentication. Optionally pass
`CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh`
to sign with a real identity for distribution; the updater accepts ad-hoc
releases and, when Developer ID signatures are present, checks consistent
TeamIdentifier/Authority across app, helper and xray (no Team ID pin).

`install.sh` backs up the previous `/Applications/Tailbar.app`, installs the
new bundle, removes any legacy LaunchDaemons/scripts, copies the embedded helper
into `/Library/PrivilegedHelperTools/app.tailbar.helper/`, installs and starts
the single `app.tailbar.helperd` LaunchDaemon (with `sudo`), then launches the
app. It never installs the old two LaunchDaemons.

### Legacy service migration

`install.sh` and `install-release.sh` detect and remove these legacy items
idempotently (with `sudo` only if at least one is present):

- `/Library/LaunchDaemons/app.tailbar.tailscaled-wrapper.plist`
- `/Library/LaunchDaemons/app.tailbar.route-watchdog.plist`
- `/Library/LaunchDaemons/homebrew.mxcl.tailscale.plist`
- `/Library/LaunchDaemons/local.tailscale-watchdog.plist`
- `/Library/LaunchDaemons/app.tailnetbridge.tailscaled-wrapper.plist`
- `/Library/LaunchDaemons/app.tailnetbridge.route-watchdog.plist`
- `/Library/LaunchDaemons/app.tailbar.helperd.plist` (the previous single helper)
- `/Library/PrivilegedHelperTools/app.tailbar.helper/`
- `/usr/local/libexec/tailbar/tailscaled-wrapper.sh` and
  `/usr/local/libexec/tailbar/tailscale-watchdog.sh` (and the directory if it
  becomes empty)

Each existing plist is booted out with `launchctl bootout system` before being
removed, and old scripts are deleted so launchd cannot reload them. The new
single helper is then installed under `app.tailbar.helperd`.
To remove legacy items manually if you do not use the installer, run the
corresponding `sudo launchctl bootout system ...` and remove only the files
listed above; do not delete unrelated custom launchd jobs.

### Upgrading from 0.5 (Tailnet Bridge / TailscaleMenuBar.app)

Version 0.6.0 renamed the app to **Tailbar**. Quit the old app and move
`/Applications/TailscaleMenuBar.app` to Trash (`install.sh` does this for you,
keeping a dated backup). Because the app identifier changed too, turn on
**Launch at login** again and re-check the settings once. The install scripts
also remove any `app.tailnetbridge.*` legacy LaunchDaemons; older manual
instructions used `/usr/local/libexec/tailnet-bridge`, which is safe to remove
if it is no longer referenced by any launchd job you want to keep.

## Managing and removing the helper

Use **Settings → Background helper** (or **Diagnostics**) to see whether the
single root LaunchDaemon `app.tailbar.helperd` is enabled, installed but not
running, or not installed; it also has a button to open Login Items &
Extensions.

To remove the UI and helper, quit Tailbar, then remove the daemon and helper
directory, and move `/Applications/Tailbar.app` to Trash:

```sh
sudo launchctl bootout system/app.tailbar.helperd 2>/dev/null || true
sudo rm -f /Library/LaunchDaemons/app.tailbar.helperd.plist
sudo rm -rf /Library/PrivilegedHelperTools/app.tailbar.helper
```

Stopping/removing the daemon sends `SIGTERM` to `TailbarHelper`, which forwards
it to the wrapper/watchdog so `tailscaled` disconnects cleanly and the watchdog
removes its routes, scoped default and exit DNS override. Verify state
manually with:

```sh
launchctl print system/app.tailbar.helperd 2>/dev/null | head
ls -l /Library/LaunchDaemons/app.tailbar.* 2>/dev/null || true
```

Tailbar installations create only `/Library/LaunchDaemons/app.tailbar.helperd.plist`
and the root-owned helper directory
`/Library/PrivilegedHelperTools/app.tailbar.helper/`; the old two shell
LaunchDaemons and `/usr/local/libexec/tailbar` are never recreated.

Logs remain at `/var/log/tailbar-tailscaled.log`,
`/var/log/tailbar-route-watchdog.log` and `/var/log/tailbar-xray.log`.

## Diagnose and roll back

`bash diagnose-network.sh` is read-only, but its output can reveal device and
IP details. Redact it before posting a bug report. If you need to fall back to
the ordinary Homebrew daemon after removing the Tailbar helper:

```sh
sudo brew services start tailscale
```

Verify routes, DNS and daemon status before assuming network access is restored.
