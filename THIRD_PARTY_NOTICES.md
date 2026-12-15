# Third-party notices

Tailbar's own source code, menu bar glyph (`TailbarGlyph` in
`Sources/main.swift`) and Dock icon (`Resources/GenerateAppIcon.swift`) are
drawn in code for this project. At runtime the app also uses the separately
installed Homebrew `tailscale` command-line tool and the macOS system tools
`netstat`, `ifconfig`, `route`, `scutil`, `networksetup`, `nc` and `curl`.

## Xray-core

Tailbar.app embeds the unmodified `xray` executable from Xray-core v26.11.9
for macOS arm64:

- Project: Xray-core — https://github.com/XTLS/Xray-core
- Exact source tag: https://github.com/XTLS/Xray-core/tree/v26.11.9
- Release asset: `Xray-macos-arm64-v8a.zip`
- License: Mozilla Public License 2.0 (MPL-2.0)
- License text bundled at `Resources/Licenses/Xray-LICENSE` and copied to
  `Tailbar.app/Contents/Resources/Licenses/Xray-LICENSE`

The helper re-signs the executable for the app bundle but does not modify its
source code. Corresponding source for v26.11.9 is available at the exact tag
link above. `geoip.dat` and `geosite.dat` from the release archive are
intentionally not extracted or bundled.

Tailscale is a trademark of Tailscale Inc. INCY and Happ are products of their
respective owners. These names are used only to identify compatibility.
Tailbar is an independent project and is not affiliated with, sponsored by, or
endorsed by any of them.
