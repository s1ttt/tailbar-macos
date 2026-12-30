#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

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

if [ "${1:-}" != "--skip-build" ]; then ./build.sh; fi
codesign --verify --deep --strict "Tailbar.app"

# Migrate legacy root services before touching the running app. If sudo is
# cancelled, the previous app installation remains intact.
migrate_legacy_services

# Prepare the new bundle before touching the running UI. Keep the previous
# installation for rollback; the single helper is installed immediately below.
install_stamp="$(date +%Y%m%d-%H%M%S)"
staged_app="/Applications/Tailbar.app.staged-$install_stamp"
backup_app="/Applications/Tailbar.app.backup-$install_stamp"
test ! -e "$staged_app"
test ! -e "$backup_app"
ditto "Tailbar.app" "$staged_app"

pkill -x Tailbar 2>/dev/null || true
if [ -e "/Applications/Tailbar.app" ]; then
  mv "/Applications/Tailbar.app" "$backup_app"
  echo "Previous UI saved to $backup_app"
fi
# Before 0.6.0 the app was installed as TailscaleMenuBar.app.
legacy_app="/Applications/TailscaleMenuBar.app"
if [ -e "$legacy_app" ]; then
  pkill -x TailscaleMenuBar 2>/dev/null || true
  mv "$legacy_app" "$legacy_app.backup-$install_stamp"
  echo "Pre-0.6 app moved to $legacy_app.backup-$install_stamp"
fi
mv "$staged_app" "/Applications/Tailbar.app"

# Install the single root helper from the embedded app bundle. The old two
# shell LaunchDaemons are never installed; legacy ones were removed above.
install_helper

open "/Applications/Tailbar.app"
echo "Installed to /Applications/Tailbar.app and launched."
