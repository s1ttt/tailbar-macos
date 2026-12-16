#!/bin/bash
# tailscaled reads HTTP(S)_PROXY only when the process starts. The bootstrap
# proxy can appear after this LaunchDaemon starts or move between clients, so
# keep the wrapper alive and restart only the child daemon when its endpoint
# changes.
#
# INCY exposes a mixed HTTP/SOCKS listener on :10808 when it runs in
# "Only proxy" mode. Happ uses :10808, :10809, or :10820. All three are usable
# as an HTTP CONNECT proxy for tailscaled's control-plane and DERP traffic.
#
# By default (TAILBAR_FOLLOW_APP=1), the wrapper ties tailscaled's lifetime to
# the Tailbar app: tailscaled starts when Tailbar is running and is stopped
# cleanly once Tailbar quits (or crashes), so no background daemon lingers when
# the menu bar app is closed. Set TAILBAR_FOLLOW_APP=0 for headless operation.
#
# Proxy transitions are debounced so brief Happ/INCY reconnects on mobile
# networks do not cause a tailscaled restart storm.
#
# A TUN client that flips the default route between the uplink and its own
# interface can make magicsock's UDP read fail with "network is unreachable".
# That receive function then exits and tailscaled never restarts it ("The
# MagicSock function ReceiveIPv4 is not running"). Only a new daemon process
# recovers, so restart the child when the warning persists while Running.

set -u
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

TAILSCALED=/opt/homebrew/opt/tailscale/bin/tailscaled
TAILSCALE=/opt/homebrew/opt/tailscale/bin/tailscale
BREW_LINK=/opt/homebrew/opt/tailscale
SOCKET=/var/run/tailscaled.socket
FOLLOW_APP="${TAILBAR_FOLLOW_APP:-1}"
XRAY_MARKER="${TAILBAR_XRAY_STATE_DIR:-/Library/Application Support/Tailbar/xray}/routes-ready.json"

child_pid=""
active_proxy=""
active_target=""
pending_proxy=""
proxy_change_polls=0
active_route_mode=""
pending_route_mode=""
route_mode_polls=0
route_restart_streak=0
route_restart_window=0
last_route_restart=0
app_absent_polls=0
stuck_polls=0
healthy_polls=0
stuck_restarts=0
last_stuck_restart=0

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

bootstrap_proxy() {
  for port in 10808 10809 10820; do
    if /usr/bin/nc -z -G 1 -w 1 127.0.0.1 "$port" </dev/null >/dev/null 2>&1; then
      printf 'http://127.0.0.1:%s' "$port"
      return 0
    fi
  done
  return 1
}

current_route_mode() {
  if [ -f "$XRAY_MARKER" ]; then
    printf 'xray'
  else
    printf 'legacy'
  fi
}

route_mode_restart_safe() {
  # Restarting tailscaled during an active connect/login would kill the
  # `tailscale up` command and can leave the UI stuck updating. Only restart
  # when the daemon is stopped/idle (or its socket is not up yet); an active
  # daemon handles the default-interface change via its own network monitor.
  local status state
  status="$(read_status_json || true)"
  [ -n "$status" ] || return 0
  state="$(printf '%s' "$status" | /usr/bin/plutil -extract BackendState raw -o - - 2>/dev/null || true)"
  [ -z "$state" ] || [ "$state" = "Stopped" ]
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

start_child() {
  local proxy="$1" route_mode="${2:-legacy}"
  if [ -n "$proxy" ]; then
    export HTTP_PROXY="$proxy"
    export HTTPS_PROXY="$proxy"
    log "starting tailscaled with proxy $proxy"
  else
    unset HTTP_PROXY HTTPS_PROXY
    log "starting tailscaled (direct, no local proxy)"
  fi
  "$TAILSCALED" &
  child_pid=$!
  active_proxy="$proxy"
  active_target="$(current_binary_target)"
  active_route_mode="$route_mode"
  pending_proxy=""
  proxy_change_polls=0
  pending_route_mode=""
  route_mode_polls=0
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
          active_proxy=""
          pending_proxy=""
          proxy_change_polls=0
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
  proxy="$(bootstrap_proxy || true)"

  if [ -z "$child_pid" ] || ! kill -0 "$child_pid" 2>/dev/null; then
    stop_child
    start_child "$proxy" "$route_mode"
    sleep 5
    continue
  fi

  # Detect Homebrew `brew upgrade tailscale` changing the /opt/homebrew/opt/tailscale
  # symlink and restart tailscaled automatically onto the new binary (no sudo prompt).
  bin_target="$(current_binary_target)"
  if [ -n "$bin_target" ] && [ -n "$active_target" ] && [ "$bin_target" != "$active_target" ] && [ -x "$TAILSCALED" ]; then
    log "tailscaled binary changed ($active_target -> $bin_target); restarting child"
    disconnect_if_running
    stop_child
    start_child "$proxy" "$route_mode"
    sleep 5
    continue
  fi

  if [ "$proxy" != "$active_proxy" ]; then
    if [ "$proxy" = "$pending_proxy" ]; then
      proxy_change_polls=$((proxy_change_polls + 1))
    else
      pending_proxy="$proxy"
      proxy_change_polls=1
    fi
    # Proxy loss gets a longer debounce (~20 s) so Happ/INCY reconnects on
    # mobile links do not trigger a kill/restart storm. A newly available proxy
    # needs 2 consecutive polls (~10 s) to confirm the listener is stable.
    required_polls=2
    if [ -z "$proxy" ]; then
      required_polls=4
    fi
    if [ "$proxy_change_polls" -ge "$required_polls" ]; then
      log "proxy changed ($active_proxy -> ${proxy:-direct}) after $proxy_change_polls polls; restarting tailscaled"
      stop_child
      start_child "$proxy" "$route_mode"
    fi
  else
    pending_proxy=""
    proxy_change_polls=0

    # Xray TUN outer mode changes the default route interface (and pf allows
    # direct egress only to the Xray server). Restart tailscaled once when the
    # watchdog routes-ready marker appears/disappears so its underlay sockets
    # bind to the new default interface. Debounced and capped to avoid storms.
    if [ "$route_mode" != "$active_route_mode" ]; then
      if [ "$route_mode" = "$pending_route_mode" ]; then
        route_mode_polls=$((route_mode_polls + 1))
      else
        pending_route_mode="$route_mode"
        route_mode_polls=1
      fi
      required_route_polls=2
      if [ "$route_mode" = "xray" ]; then required_route_polls=1; fi
      if [ "$route_mode_polls" -ge "$required_route_polls" ]; then
        now=$(date +%s)
        if [ $((now - route_restart_window)) -ge 120 ]; then
          route_restart_window=$now
          route_restart_streak=0
        fi
        if [ $((now - last_route_restart)) -ge 15 ] && [ "$route_restart_streak" -lt 3 ] && route_mode_restart_safe; then
          log "route mode changed ($active_route_mode -> $route_mode); restarting idle tailscaled"
          route_restart_streak=$((route_restart_streak + 1))
          last_route_restart=$now
          stop_child
          active_route_mode=""
          pending_route_mode=""
          route_mode_polls=0
          sleep 1
          continue
        elif [ "$route_mode_polls" -ge "$required_route_polls" ]; then
          # Active daemon will follow the default-interface change itself;
          # stop trying to restart it for this transition.
          log "route mode changed ($active_route_mode -> $route_mode); keeping active tailscaled"
          active_route_mode="$route_mode"
          pending_route_mode=""
          route_mode_polls=0
        fi
      fi
    else
      pending_route_mode=""
      route_mode_polls=0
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
  fi

  sleep 5
done
