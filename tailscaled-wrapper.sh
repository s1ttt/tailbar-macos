#!/bin/bash
# Runs tailscaled directly (no external local proxy) and keeps it healthy.
#
# By default (TAILBAR_FOLLOW_APP=1), the wrapper ties tailscaled's lifetime to
# the Tailbar app: tailscaled starts when Tailbar is running and is stopped
# cleanly once Tailbar quits (or crashes), so no background daemon lingers when
# the menu bar app is closed. Set TAILBAR_FOLLOW_APP=0 for headless operation.
#
# It also records the route mode marker written by the built-in Xray helper
# and restarts the child if Homebrew upgrades tailscale or if magicsock's UDP
# receive function stops running while Tailscale reports Running.
set -u
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

TAILSCALED=/opt/homebrew/opt/tailscale/bin/tailscaled
TAILSCALE=/opt/homebrew/opt/tailscale/bin/tailscale
BREW_LINK=/opt/homebrew/opt/tailscale
SOCKET=/var/run/tailscaled.socket
FOLLOW_APP="${TAILBAR_FOLLOW_APP:-1}"
XRAY_MARKER="${TAILBAR_XRAY_STATE_DIR:-/Library/Application Support/Tailbar/xray}/routes-ready.json"

child_pid=""
active_target=""
active_route_mode=""
route_restart_streak=0
route_restart_window=0
last_route_restart=0
app_absent_polls=0
stuck_polls=0
healthy_polls=0
stuck_restarts=0
last_stuck_restart=0
last_external_log=0

CONFLICTING_BREW_LABELS=(
  sh.brew.tailscale
  homebrew.mxcl.tailscale
)

log() {
  echo "$(date '+%F %T') [tailbar-wrapper] $*"
}

run_with_timeout() {
  local secs="$1"; shift
  "$@" &
  local cmd_pid=$!
  (
    sleep "$secs"
    kill -TERM "$cmd_pid" 2>/dev/null || true
    sleep 1
    kill -KILL "$cmd_pid" 2>/dev/null || true
  ) &
  local timer_pid=$!
  wait "$cmd_pid" 2>/dev/null
  local rc=$?
  kill "$timer_pid" 2>/dev/null || true
  wait "$timer_pid" 2>/dev/null || true
  return "$rc"
}

app_running() {
  /usr/bin/pgrep -x Tailbar >/dev/null 2>&1
}

current_route_mode() {
  if [ -f "$XRAY_MARKER" ]; then
    printf 'xray'
  else
    printf 'direct'
  fi
}

read_status_json() {
  [ -S "$SOCKET" ] || return 1
  run_with_timeout 5 "$TAILSCALE" --socket="$SOCKET" status --json 2>/dev/null
}

receive_func_stuck() {
  local status
  status="$(read_status_json || true)"
  [ -n "$status" ] || return 1
  printf '%s' "$status" | grep -q '"BackendState"[[:space:]]*:[[:space:]]*"Running"' || return 1
  printf '%s' "$status" | grep -q 'MagicSock function Receive[A-Za-z0-9]* is not running'
}

disconnect_if_running() {
  [ -S "$SOCKET" ] || return 0
  local status
  status="$(read_status_json || true)"
  if printf '%s' "$status" | grep -q '"BackendState"[[:space:]]*:[[:space:]]*"Running"'; then
    log "Tailbar exited while VPN was Running; disconnecting cleanly"
    run_with_timeout 4 "$TAILSCALE" --socket="$SOCKET" down >/dev/null 2>&1 || true
  fi
}

stop_child() {
  if [ -n "$child_pid" ] && kill -0 "$child_pid" 2>/dev/null; then
    kill -TERM "$child_pid" 2>/dev/null || true
    local waited=0
    while [ "$waited" -lt 10 ] && kill -0 "$child_pid" 2>/dev/null; do
      sleep 0.5
      waited=$((waited + 1))
    done
    if kill -0 "$child_pid" 2>/dev/null; then
      log "tailscaled (pid $child_pid) did not exit after SIGTERM; sending SIGKILL"
      kill -KILL "$child_pid" 2>/dev/null || true
    fi
    wait "$child_pid" 2>/dev/null || true
  fi
  child_pid=""
  if [ -S "$SOCKET" ] && ! /usr/bin/pgrep -x tailscaled >/dev/null 2>&1; then
    rm -f "$SOCKET" 2>/dev/null || true
  fi
}

current_binary_target() {
  /usr/bin/readlink "$BREW_LINK" 2>/dev/null || /usr/bin/stat -f '%i:%m' "$TAILSCALED" 2>/dev/null || true
}

external_tailscaled_running() {
  local pids pid
  pids="$(/usr/bin/pgrep -x tailscaled 2>/dev/null || true)"
  [ -n "$pids" ] || return 1
  for pid in $pids; do
    if [ -z "$child_pid" ] || [ "$pid" != "$child_pid" ]; then
      return 0
    fi
  done
  return 1
}

reclaim_conflicting_brew_daemon() {
  local label plist unloaded=0
  for label in "${CONFLICTING_BREW_LABELS[@]}"; do
    plist="/Library/LaunchDaemons/${label}.plist"
    if /bin/launchctl print "system/${label}" >/dev/null 2>&1 || [ -e "$plist" ] || [ -L "$plist" ]; then
      log "unloading conflicting Homebrew LaunchDaemon ${label} so Tailbar owns tailscaled"
      /bin/launchctl bootout system "$plist" >/dev/null 2>&1 || \
        /bin/launchctl bootout "system/${label}" >/dev/null 2>&1 || true
      /bin/launchctl disable "system/${label}" >/dev/null 2>&1 || true
      if [ -e "$plist" ] || [ -L "$plist" ]; then
        rm -f "$plist" 2>/dev/null || true
      fi
      unloaded=1
    fi
  done
  if [ "$unloaded" = "1" ]; then
    local waited=0
    while [ "$waited" -lt 10 ] && external_tailscaled_running; do
      sleep 0.5
      waited=$((waited + 1))
    done
  fi
}

start_child() {
  local route_mode="${1:-direct}"
  unset HTTP_PROXY HTTPS_PROXY http_proxy https_proxy ALL_PROXY all_proxy NO_PROXY no_proxy
  log "starting tailscaled directly"
  "$TAILSCALED" &
  child_pid=$!
  active_target="$(current_binary_target)"
  active_route_mode="$route_mode"
  stuck_polls=0
  healthy_polls=0
}

trap 'stop_child; exit 0' TERM INT HUP

while true; do
  if [ "$FOLLOW_APP" = "1" ]; then
    if ! app_running; then
      if [ -n "$child_pid" ] && kill -0 "$child_pid" 2>/dev/null; then
        app_absent_polls=$((app_absent_polls + 1))
        # Short grace period (~2-4 s) avoids churning tailscaled when install.sh
        # replaces Tailbar.app, while stopping promptly after a real Quit.
        if [ "$app_absent_polls" -ge 2 ]; then
          log "Tailbar is not running; stopping tailscaled"
          disconnect_if_running
          stop_child
          stuck_polls=0
          healthy_polls=0
          stuck_restarts=0
        fi
      else
        child_pid=""
      fi
      sleep 2
      continue
    fi
    app_absent_polls=0
  fi

  route_mode="$(current_route_mode)"

  if [ -z "$child_pid" ] || ! kill -0 "$child_pid" 2>/dev/null; then
    stop_child
    if external_tailscaled_running; then
      reclaim_conflicting_brew_daemon
    fi
    if external_tailscaled_running; then
      # Never spawn a second tailscaled while another one holds the socket:
      # a crashing tailscaled initializes darwinConfigurator before failing
      # safesocket.Listen and wipes macOS DNS (100.100.100.100) on exit.
      now=$(date +%s)
      if [ $((now - last_external_log)) -ge 60 ]; then
        log "another tailscaled is already running; waiting instead of spawning a duplicate"
        last_external_log=$now
      fi
      sleep 15
      continue
    fi
    last_external_log=0
    start_child "$route_mode"
    sleep 5
    continue
  fi

  # Detect Homebrew `brew upgrade tailscale` changing /opt/homebrew/opt/tailscale
  # symlink and restart tailscaled automatically onto the new binary (no sudo prompt).
  bin_target="$(current_binary_target)"
  if [ -n "$bin_target" ] && [ -n "$active_target" ] && [ "$bin_target" != "$active_target" ] && [ -x "$TAILSCALED" ]; then
    log "tailscaled binary changed ($active_target -> $bin_target); restarting child"
    disconnect_if_running
    stop_child
    start_child "$route_mode"
    sleep 5
    continue
  fi

  # Route-mode switches (Direct <-> Xray) are handled by Tailscale's own
  # network monitor: it rebinds sockets when the default/interface set
  # changes. Never kill tailscaled here: restarting it during a connect or
  # login races `tailscale up` and produces EOF / missing-socket alerts.
  if [ "$route_mode" != "$active_route_mode" ]; then
    log "route mode changed ($active_route_mode -> $route_mode); keeping tailscaled running"
    active_route_mode="$route_mode"
  fi

  if receive_func_stuck; then
    stuck_polls=$((stuck_polls + 1))
    healthy_polls=0
    now=$(date +%s)
    # Persistent for ~15 s, at most 3 restarts in a row and 60 s apart: if the
    # TUN keeps flapping, restarting more often would not help.
    if [ "$stuck_polls" -ge 3 ] && [ "$stuck_restarts" -lt 3 ] && [ $((now - last_stuck_restart)) -ge 60 ]; then
      log "magicsock receive function stopped; restarting tailscaled"
      stuck_restarts=$((stuck_restarts + 1))
      last_stuck_restart=$now
      stuck_polls=0
      stop_child
      continue
    fi
  else
    stuck_polls=0
    healthy_polls=$((healthy_polls + 1))
    if [ "$healthy_polls" -ge 12 ]; then
      stuck_restarts=0
      route_restart_streak=0
      route_restart_window=0
    fi
  fi

  sleep 5
done
