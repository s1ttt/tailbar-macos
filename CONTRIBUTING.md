# Contributing

This is an independent community project. Please open an issue before a large
change, especially anything that changes routes, DNS, launchd services, or the
`tailscaled` process lifecycle.

## Local checks

On Apple Silicon macOS 15 or later:

```sh
bash -n build.sh install.sh install-release.sh tailscaled-wrapper.sh tailscale-watchdog.sh diagnose-network.sh
plutil -lint Resources/Info.plist launchd/*.plist
./build.sh
./Tailbar.app/Contents/MacOS/Tailbar --self-test
codesign --verify --deep --strict Tailbar.app
```

`build.sh` ad-hoc signs by default; the single root helper is installed as the
LaunchDaemon `app.tailbar.helperd` by the install scripts, so no Developer ID
or notarization is required (set `CODESIGN_IDENTITY="Developer ID Application:
..."` only if you want a custom distribution signature). Do not run the helper
or install scripts against your live system while testing changes.

Self-tests do not connect to a tailnet or modify VPN settings. Test network
changes separately on a machine where temporary loss of connectivity is safe.

## Privacy before submitting

Do not include real account names, tailnet names, device IDs, auth URLs,
subscription URLs, proxy credentials, IP addresses, `tailscale status --json`
output, route dumps, or screenshots of a live network. Use synthetic examples.
The repository ignores the original author's local working notes; please keep
your own diagnostics outside Git as well.

By contributing, you agree to license your contribution under BSD-3-Clause.

## Releasing

1. Bump `CFBundleShortVersionString` and `CFBundleVersion` in
   `Resources/Info.plist`, move the CHANGELOG entries under the new version,
   add `release-notes/vX.Y.Z.md`, and update the ZIP name in README.md and
   docs/INSTALL.md.
2. After that lands on `main`, run the **Release** workflow (Actions tab) with
   the version. It builds and self-tests on Apple Silicon, then publishes
   `vX.Y.Z` with the DMG, ZIP, `.sha256`, `SHA256SUMS.txt`, and the release
   notes. The embedded helper and daemon plist are inside `Tailbar.app`; there
   is no separate services tarball.
