#!/bin/bash
# Download, verify, and install the latest Tailbar release from GitHub.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/s1ttt/tailbar-macos/main/install-release.sh | bash
#   curl -fsSL https://raw.githubusercontent.com/s1ttt/tailbar-macos/main/install-release.sh | bash -s -- --with-services
#
# Options:
#   --with-services   Also install/update the optional root bootstrap proxy
#                     wrapper and INCY/Happ route watchdog LaunchDaemons (uses sudo).
#   --version X.Y.Z   Install a specific release version instead of the latest.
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
      [ -n "$VERSION" ] || { echo "Error: --version requires a value (e.g. 0.7.0)" >&2; exit 1; }
      ;;
    --no-launch) LAUNCH=false ;;
    -h|--help)
      sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
  shift
done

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
codesign --verify --deep --strict "$APP_SRC"

# Remove quarantine on user-initiated CLI install so Gatekeeper does not block launch.
xattr -dr com.apple.quarantine "$APP_SRC" 2>/dev/null || true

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
  SVC_NAME="Tailbar-v${VERSION}-services.tar.gz"
  SUMS_NAME="SHA256SUMS.txt"
  echo "Downloading optional wrapper and route-watchdog services..."
  curl -fsSL --retry 3 -o "$TMP_DIR/$SVC_NAME" "${BASE_URL}/${SVC_NAME}"
  curl -fsSL --retry 3 -o "$TMP_DIR/$SUMS_NAME" "${BASE_URL}/${SUMS_NAME}"
  (cd "$TMP_DIR" && grep " ${SVC_NAME}\$" "$SUMS_NAME" | shasum -a 256 -c -)

  mkdir -p "$TMP_DIR/services"
  tar -xzf "$TMP_DIR/$SVC_NAME" -C "$TMP_DIR/services"

  echo "Installing root LaunchDaemons (sudo required)..."
  sudo -v
  # Stop ordinary Homebrew tailscale service and any legacy Tailbar/Tailnet Bridge daemons.
  sudo brew services stop tailscale 2>/dev/null || true
  for legacy in \
    /Library/LaunchDaemons/homebrew.mxcl.tailscale.plist \
    /Library/LaunchDaemons/local.tailscale-watchdog.plist \
    /Library/LaunchDaemons/app.tailnetbridge.tailscaled-wrapper.plist \
    /Library/LaunchDaemons/app.tailnetbridge.route-watchdog.plist \
    /Library/LaunchDaemons/app.tailbar.tailscaled-wrapper.plist \
    /Library/LaunchDaemons/app.tailbar.route-watchdog.plist; do
    if [ -e "$legacy" ]; then
      sudo launchctl bootout system "$legacy" 2>/dev/null || true
    fi
  done
  sudo rm -f \
    /Library/LaunchDaemons/local.tailscale-watchdog.plist \
    /Library/LaunchDaemons/app.tailnetbridge.tailscaled-wrapper.plist \
    /Library/LaunchDaemons/app.tailnetbridge.route-watchdog.plist

  sudo install -d -m 755 /usr/local/libexec/tailbar
  sudo install -m 755 "$TMP_DIR/services/tailscaled-wrapper.sh" /usr/local/libexec/tailbar/tailscaled-wrapper.sh
  sudo install -m 755 "$TMP_DIR/services/tailscale-watchdog.sh" /usr/local/libexec/tailbar/tailscale-watchdog.sh
  sudo install -m 644 "$TMP_DIR/services/launchd/app.tailbar.tailscaled-wrapper.plist" /Library/LaunchDaemons/app.tailbar.tailscaled-wrapper.plist
  sudo install -m 644 "$TMP_DIR/services/launchd/app.tailbar.route-watchdog.plist" /Library/LaunchDaemons/app.tailbar.route-watchdog.plist
  sudo launchctl bootstrap system /Library/LaunchDaemons/app.tailbar.tailscaled-wrapper.plist
  sudo launchctl bootstrap system /Library/LaunchDaemons/app.tailbar.route-watchdog.plist
  echo "Installed and started app.tailbar.tailscaled-wrapper and app.tailbar.route-watchdog."
else
  if [ ! -S /var/run/tailscaled.socket ] && \
     [ ! -e /Library/LaunchDaemons/app.tailbar.tailscaled-wrapper.plist ] && \
     [ ! -e /Library/LaunchDaemons/homebrew.mxcl.tailscale.plist ]; then
    echo ""
    echo "Next step: start the Homebrew tailscaled daemon:"
    echo "  Ordinary network:   sudo brew services start tailscale"
    echo "  With INCY / Happ:   curl -fsSL https://raw.githubusercontent.com/${REPO}/main/install-release.sh | bash -s -- --with-services"
  fi
fi

if $LAUNCH; then
  open "/Applications/Tailbar.app"
  echo "Launched Tailbar."
fi
