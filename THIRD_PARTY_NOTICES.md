# Third-party notices

Tailbar's own source code, menu bar glyph (`TailbarGlyph` in
`Sources/main.swift`) and Dock icon (`Resources/GenerateAppIcon.swift`) are
drawn in code for this project. At runtime the app also uses the separately
installed Homebrew `tailscale` command-line tool and the macOS system tools
`netstat`, `ifconfig`, `route`, `scutil`, `networksetup`, `nc` and `curl`.

## Xray-core

Tailbar.app embeds the unmodified `xray` executable and the `geoip.dat` /
`geosite.dat` routing datasets from the official Xray-core v26.11.9
`Xray-macos-arm64-v8a.zip` release for macOS arm64:

- Project: Xray-core — https://github.com/XTLS/Xray-core
- Exact source tag: https://github.com/XTLS/Xray-core/tree/v26.11.9
- Release asset: `Xray-macos-arm64-v8a.zip`
- License: Mozilla Public License 2.0 (MPL-2.0)
- License text bundled at `Resources/Licenses/Xray-LICENSE` and copied to
  `Tailbar.app/Contents/Resources/Licenses/Xray-LICENSE`

The build re-signs the unmodified executable for the app bundle.
Corresponding source for v26.11.9 is available at the exact tag link above.
The geodata files are installed next to the helper's `xray` executable so
Xray can resolve `geoip:` / `geosite:` routing rules.

Tailscale is a trademark of Tailscale Inc. INCY and Happ are products of their
respective owners. These names are used only to identify compatibility.
Tailbar is an independent project and is not affiliated with, sponsored by, or
endorsed by any of them.
