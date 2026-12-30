#!/bin/bash
# Download, verify, and install the latest Tailbar release from GitHub.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/s1ttt/tailbar-macos/main/install-release.sh | bash
#
# Options:
#   --with-services   Deprecated compatibility flag. The single root helper is
#                     embedded in Tailbar.app and installed by this script as
#                     app.tailbar.helperd, so no separate services download is
#                     needed. Legacy root LaunchDaemons are migrated away.
#   --version X.Y.Z   Install a specific release version (e.g. 0.10.6) instead of the latest.
#   --no-launch       Do not open Tailbar.app after installing.
#   -h, --help        Show this help message.

set -euo pipefail

REPO="s1ttt/tailbar-macos"
WITH_SERVICES=false
VERSION=""
LAUNCH=true

while [ $# -gt 0 ]; do
  case "$1" in
    --with-services) WITH_SERVICES=true ;;
    --version)
      shift
      VERSION="${1:-}"
      VERSION="${VERSION#v}"
      [ -n "$VERSION" ] || { echo "Error: --version requires a value (e.g. 0.10.6)" >&2; exit 1; }
      ;;
    --no-launch) LAUNCH=false ;;
    -h|--help)
      sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
  shift
done

HELPER_LABEL="app.tailbar.helperd"
HELPER_DIR="/Library/PrivilegedHelperTools/app.tailbar.helper"
HELPER_PLIST="/Library/LaunchDaemons/${HELPER_LABEL}.plist"

LEGACY_LAUNCHD_LABELS=(
  app.tailbar.tailscaled-wrapper
  app.tailbar.route-watchdog
  sh.brew.tailscale
  homebrew.mxcl.tailscale
  local.tailscale-watchdog
  app.tailnetbridge.tailscaled-wrapper
  app.tailnetbridge.route-watchdog
  app.tailbar.helperd
)

LEGACY_USER_LAUNCHD_LABELS=(
  sh.brew.tailscale
  homebrew.mxcl.tailscale
)

legacy_services_present() {
  local label plist
  for label in "${LEGACY_LAUNCHD_LABELS[@]}"; do
    plist="/Library/LaunchDaemons/$label.plist"
    if [ -e "$plist" ] || [ -L "$plist" ]; then
      return 0
    fi
  done
  for label in "${LEGACY_USER_LAUNCHD_LABELS[@]}"; do
    plist="$HOME/Library/LaunchAgents/$label.plist"
    if [ -e "$plist" ] || [ -L "$plist" ]; then
      return 0
    fi
  done
  if [ -e /usr/local/libexec/tailbar/tailscaled-wrapper.sh ] || \
     [ -e /usr/local/libexec/tailbar/tailscale-watchdog.sh ] || \
     [ -e "$HELPER_DIR" ]; then
    return 0
  fi
  return 1
}

migrate_legacy_services() {
  local label plist
  if ! legacy_services_present; then
    return 0
  fi
  echo "Legacy Tailbar/Homebrew LaunchDaemons found; removing them before installing the single Tailbar helper (sudo required)..."
  sudo -v
  for label in "${LEGACY_LAUNCHD_LABELS[@]}"; do
    plist="/Library/LaunchDaemons/$label.plist"
    sudo launchctl bootout system "$plist" 2>/dev/null || \
      sudo launchctl bootout "system/$label" 2>/dev/null || true
    if [ -e "$plist" ] || [ -L "$plist" ]; then
      sudo rm -f "$plist"
      echo "Removed legacy LaunchDaemon $label"
    fi
  done
  local uid
  uid="$(id -u)"
  for label in "${LEGACY_USER_LAUNCHD_LABELS[@]}"; do
    plist="$HOME/Library/LaunchAgents/$label.plist"
    launchctl bootout "gui/$uid" "$plist" 2>/dev/null || \
      launchctl bootout "gui/$uid/$label" 2>/dev/null || true
    if [ -e "$plist" ] || [ -L "$plist" ]; then
      rm -f "$plist"
      echo "Removed legacy LaunchAgent $label"
    fi
  done
  sudo rm -f \
    /usr/local/libexec/tailbar/tailscaled-wrapper.sh \
    /usr/local/libexec/tailbar/tailscale-watchdog.sh
  sudo rmdir /usr/local/libexec/tailbar 2>/dev/null || true
  sudo rm -rf "$HELPER_DIR"
}

install_helper() {
  local helper="/Applications/Tailbar.app/Contents/Library/HelperTools/TailbarHelper"
  local xray_dir="/Applications/Tailbar.app/Contents/Library/HelperTools"
  local xray="$xray_dir/xray"
  local res="/Applications/Tailbar.app/Contents/Resources/Helper"
  if [ ! -x "$helper" ] || [ ! -x "$xray" ] || \
     [ ! -f "$xray_dir/geoip.dat" ] || [ ! -f "$xray_dir/geosite.dat" ] || \
     [ ! -f "$res/app.tailbar.helperd.plist" ]; then
    echo "Error: embedded helper files (TailbarHelper, xray, geodata, worker scripts) are missing from /Applications/Tailbar.app." >&2
    return 1
  fi
  echo "Installing Tailbar's single root helper LaunchDaemon ($HELPER_LABEL, sudo required)..."
  sudo -v
  sudo install -d -m 755 -o root -g wheel "$HELPER_DIR" "$HELPER_DIR/Resources"
  sudo install -m 755 -o root -g wheel "$helper" "$HELPER_DIR/TailbarHelper"
  sudo install -m 755 -o root -g wheel "$xray" "$HELPER_DIR/xray"
  sudo install -m 644 -o root -g wheel "$xray_dir/geoip.dat" "$HELPER_DIR/geoip.dat"
  sudo install -m 644 -o root -g wheel "$xray_dir/geosite.dat" "$HELPER_DIR/geosite.dat"
  sudo install -m 755 -o root -g wheel "$res/tailscaled-wrapper.sh" "$HELPER_DIR/Resources/tailscaled-wrapper.sh"
  sudo install -m 755 -o root -g wheel "$res/tailscale-watchdog.sh" "$HELPER_DIR/Resources/tailscale-watchdog.sh"
  sudo install -m 644 -o root -g wheel "$res/app.tailbar.helperd.plist" "$HELPER_PLIST"
  sudo chown root:wheel "$HELPER_PLIST"
  sudo launchctl bootout system/"$HELPER_LABEL" 2>/dev/null || true
  sudo launchctl enable system/"$HELPER_LABEL" 2>/dev/null || true
  sudo launchctl bootstrap system "$HELPER_PLIST" 2>/dev/null || true
  sudo launchctl kickstart -k system/"$HELPER_LABEL" 2>/dev/null || true
  if sudo launchctl print system/"$HELPER_LABEL" >/dev/null 2>&1; then
    echo "Installed and started single Tailbar helper ($HELPER_LABEL)."
    return 0
  fi
  echo "Error: failed to start Tailbar helper ($HELPER_LABEL)." >&2
  return 1
}

if [ "$(uname -s)" != "Darwin" ] || [ "$(uname -m)" != "arm64" ]; then
  echo "Error: Tailbar requires macOS on Apple Silicon (arm64)." >&2
  exit 1
fi

if [ ! -x /opt/homebrew/opt/tailscale/bin/tailscale ]; then
  if command -v brew >/dev/null 2>&1; then
    echo "Homebrew tailscale CLI/daemon not found. Installing via brew..."
    brew install tailscale
  else
    echo "Warning: /opt/homebrew/opt/tailscale/bin/tailscale was not found."
    echo "Install Homebrew (https://brew.sh) and run: brew install tailscale"
  fi
fi

if [ -z "$VERSION" ]; then
  echo "Checking latest Tailbar release..."
  latest_url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/${REPO}/releases/latest")"
  tag="${latest_url##*/}"
  VERSION="${tag#v}"
  if [ -z "$VERSION" ] || [ "$VERSION" = "latest" ]; then
    echo "Error: could not resolve latest release tag from ${latest_url}" >&2
    exit 1
  fi
fi

BASE_URL="https://github.com/${REPO}/releases/download/v${VERSION}"
ZIP_NAME="Tailbar-v${VERSION}-macos-arm64.zip"
SHA_NAME="${ZIP_NAME}.sha256"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tailbar-install.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "Downloading Tailbar v${VERSION}..."
curl -fsSL --retry 3 -o "$TMP_DIR/$ZIP_NAME" "${BASE_URL}/${ZIP_NAME}"
curl -fsSL --retry 3 -o "$TMP_DIR/$SHA_NAME" "${BASE_URL}/${SHA_NAME}"

echo "Verifying SHA-256 checksum..."
(cd "$TMP_DIR" && shasum -a 256 -c "$SHA_NAME")

echo "Extracting Tailbar.app..."
ditto -x -k "$TMP_DIR/$ZIP_NAME" "$TMP_DIR/extracted"
APP_SRC="$TMP_DIR/extracted/Tailbar.app"
test -d "$APP_SRC"
test -x "$APP_SRC/Contents/Library/HelperTools/TailbarHelper"
test -x "$APP_SRC/Contents/Library/HelperTools/xray"
test -f "$APP_SRC/Contents/Library/HelperTools/geoip.dat"
test -f "$APP_SRC/Contents/Library/HelperTools/geosite.dat"
test -f "$APP_SRC/Contents/Resources/Licenses/Xray-LICENSE"
test -x "$APP_SRC/Contents/Resources/Helper/tailscaled-wrapper.sh"
test -x "$APP_SRC/Contents/Resources/Helper/tailscale-watchdog.sh"
test -f "$APP_SRC/Contents/Resources/Helper/app.tailbar.helperd.plist"
codesign --verify --deep --strict "$APP_SRC"

# Remove quarantine on user-initiated CLI install so Gatekeeper does not block launch.
xattr -dr com.apple.quarantine "$APP_SRC" 2>/dev/null || true

# Migrate legacy root services before replacing the running app. If sudo is
# cancelled, the previous installation remains intact.
migrate_legacy_services

install_stamp="$(date +%Y%m%d-%H%M%S)"
staged_app="/Applications/Tailbar.app.staged-$install_stamp"
backup_app="/Applications/Tailbar.app.backup-$install_stamp"
ditto "$APP_SRC" "$staged_app"

pkill -x Tailbar 2>/dev/null || true
if [ -e "/Applications/Tailbar.app" ]; then
  mv "/Applications/Tailbar.app" "$backup_app"
  echo "Previous app backed up to $backup_app"
fi
if [ -e "/Applications/TailscaleMenuBar.app" ]; then
  pkill -x TailscaleMenuBar 2>/dev/null || true
  mv "/Applications/TailscaleMenuBar.app" "/Applications/TailscaleMenuBar.app.backup-$install_stamp"
  echo "Legacy TailscaleMenuBar.app moved aside."
fi
mv "$staged_app" "/Applications/Tailbar.app"
echo "Installed /Applications/Tailbar.app (v${VERSION})."

if $WITH_SERVICES; then
  echo "Note: --with-services is deprecated. Tailbar's single embedded helper is installed as app.tailbar.helperd."
fi

# The new app embeds one helper. Install it as the single root LaunchDaemon;
# the old two shell LaunchDaemons are never installed and were removed above.
install_helper

if $LAUNCH; then
  open "/Applications/Tailbar.app"
  echo "Launched Tailbar."
else
  echo "Open /Applications/Tailbar.app to finish."
fi
