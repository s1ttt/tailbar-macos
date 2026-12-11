#!/bin/bash
# INCY replaces the unscoped default route. More-specific IPv4 halves let
# Tailscale's selected exit node win without deleting INCY's underlay routes.
# Scope: INCY TUN (198.18.0.2), whose helper pins its server/DNS via the uplink.
# Proxy-only needs separate upstream bypass handling; do not install here.
set -u
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
TS=/opt/homebrew/opt/tailscale/bin/tailscale
SOCKET=/var/run/tailscaled.socket
owned_if=""
owned_routes=""
owned_exit_id=""

log() {
  echo "$(date '+%F %T') [tailbar-watchdog] $*"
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

field() { /usr/bin/plutil -extract "$1" raw -o - - 2>/dev/null; }
route_if() { /sbin/route -n get "$1" 2>/dev/null | awk '/interface:/{print $2}'; }
iface_has_ipv4() {
  [ -n "$1" ] || return 1
  /sbin/ifconfig "$1" 2>/dev/null | awk '$1=="inet" {found=1} END {exit !found}'
}
exact_half_if() {
  local dest
  case "$1" in 0.0.0.0/1) dest=0/1 ;; 128.0.0.0/1) dest=128.0/1 ;; *) return 1 ;; esac
  /usr/sbin/netstat -rn -f inet | awk -v dest="$dest" '$1 == dest {print $4; exit}'
}
cleanup() {
  for half in $owned_routes; do
    if [ "$(exact_half_if "$half")" = "$owned_if" ]; then
      /sbin/route -n delete -net "$half" -interface "$owned_if" >/dev/null 2>&1 || true
      log "removed $half via $owned_if"
    fi
  done
  owned_routes=""
  owned_if=""
  owned_exit_id=""
}
trap 'cleanup; exit 0' TERM INT HUP

last_tick=$(date +%s)
hold_until=0
unreadable_ticks=0
missing_default_ticks=0
reinstall_streak=0

while true; do
  now=$(date +%s)
  # Ticks are 3 s apart; a long gap means the Mac slept. While the link was
  # down INCY may have lost the host route to its own server, and our /1
  # routes would then send that traffic into Tailscale, whose underlay is
  # INCY: a loop. Drop them now and let both clients settle before re-adding.
  if [ $((now - last_tick)) -gt 30 ]; then
    cleanup
    hold_until=$((now + 20))
    missing_default_ticks=0
    reinstall_streak=0
    log "wake detected; split routes held for 20 s"
  fi
  last_tick=$now

  # Never leave /1 routes pointing into a tunnel interface that lost its IPv4
  # address or disappeared (e.g. tailscaled crashed or restarted).
  if [ -n "$owned_if" ] && ! iface_has_ipv4 "$owned_if"; then
    log "owned interface $owned_if is down; cleaning up split routes"
    cleanup
  fi

  # When tailscaled is not running (e.g. Tailbar was quit), stay completely out
  # of the way so Happ/INCY routes are never touched.
  if [ ! -S "$SOCKET" ]; then
    if [ -n "$owned_routes" ]; then cleanup; fi
    unreadable_ticks=0
    missing_default_ticks=0
    reinstall_streak=0
    sleep 3
    continue
  fi

  status=$(run_with_timeout 5 "$TS" --socket="$SOCKET" status --json 2>/dev/null || true)
  state=$(printf '%s' "$status" | field BackendState || true)
  exit_id=$(printf '%s' "$status" | field ExitNodeStatus.ID || true)
  self_ip=$(printf '%s' "$status" | field Self.TailscaleIPs.0 || true)

  if [ -z "$state" ]; then
    unreadable_ticks=$((unreadable_ticks + 1))
    # One unreadable tick can happen during a transient socket hiccup; two in a
    # row means tailscaled is gone or wedged — drop /1 routes to avoid blackhole.
    if [ "$unreadable_ticks" -ge 2 ] && [ -n "$owned_routes" ]; then
      log "tailscaled unreachable for $unreadable_ticks ticks; cleaning up split routes"
      cleanup
    fi
    sleep 3
    continue
  fi
  unreadable_ticks=0

  ts_if=""
  if [ -n "$self_ip" ]; then
    for iface in $(/sbin/ifconfig -l); do
      case "$iface" in utun*)
        if /sbin/ifconfig "$iface" 2>/dev/null | awk -v ip="$self_ip" '$1=="inet" && $2==ip {found=1} END {exit !found}'; then
          ts_if="$iface"
          break
        fi ;;
      esac
    done
  fi

  incy_tun=false
  incy_if=""
  happ_tun=false
  for iface in $(/sbin/ifconfig -l); do
    case "$iface" in utun*)
      if /sbin/ifconfig "$iface" 2>/dev/null | awk '$1=="inet" && $2=="198.18.0.2" {found=1} END {exit !found}'; then
        incy_tun=true
        incy_if="$iface"
      elif /sbin/ifconfig "$iface" 2>/dev/null | awk '$1=="inet" && $2 ~ /^169\.254\.10\./ {found=1} END {exit !found}'; then
        happ_tun=true
      fi ;;
    esac
  done

  # Debounce missing default-route restoration (2 ticks = ~6 s) so we never
  # race with Happ/INCY mid-reconnect when they briefly delete and re-add /0.
  if [ -z "$(route_if default)" ]; then
    missing_default_ticks=$((missing_default_ticks + 1))
  else
    missing_default_ticks=0
  fi

  if [ "$missing_default_ticks" -ge 2 ]; then
    if $incy_tun; then
      if /sbin/route -n add default -interface "$incy_if" >/dev/null 2>&1; then
        log "restored missing default route via INCY $incy_if"
        missing_default_ticks=0
      fi
    elif ! $happ_tun; then
      # Without INCY or Happ TUN, an exit-node teardown can leave Wi-Fi up with
      # no unscoped default at all. Restore from the uplink's scoped default,
      # only if that uplink interface still carries an IPv4 address.
      read -r uplink uplink_if <<EOF
$(/usr/sbin/netstat -rn -f inet | awk '$1 == "default" && $3 ~ /I/ && $4 !~ /^utun/ && $2 ~ /^[0-9.]+$/ {print $2, $4; exit}')
EOF
      if [ -n "${uplink:-}" ] && [ -n "${uplink_if:-}" ] && iface_has_ipv4 "$uplink_if"; then
        if /sbin/route -n add default "$uplink" >/dev/null 2>&1; then
          log "restored missing default route via $uplink ($uplink_if)"
          missing_default_ticks=0
        fi
      fi
    fi
  fi

  if [ "$now" -lt "$hold_until" ]; then
    :
  elif [ "$state" = Running ] && [ -n "$exit_id" ] && [ -n "$ts_if" ] && $incy_tun; then
    if [ -n "$owned_if" ] && [ "$owned_if" != "$ts_if" ]; then
      cleanup
      reinstall_streak=0
    fi
    if [ -n "$owned_exit_id" ] && [ "$owned_exit_id" != "$exit_id" ]; then
      reinstall_streak=0
    fi
    had_owned="$owned_routes"
    owned_if="$ts_if"
    owned_exit_id="$exit_id"
    reinstalled=false
    for half in 0.0.0.0/1 128.0.0.0/1; do
      existing=$(exact_half_if "$half")
      # Never replace another program's more-specific routes.
      if [ -z "$existing" ]; then
        if /sbin/route -n add -net "$half" -interface "$ts_if" >/dev/null 2>&1; then
          case " $had_owned " in *" $half "*) reinstalled=true ;; esac
          case " $owned_routes " in *" $half "*) ;; *) owned_routes="$owned_routes $half" ;; esac
          log "installed $half via $ts_if for exit node $exit_id"
        fi
      fi
    done
    # If another client or configd keeps deleting our /1 routes, back off
    # instead of tight-looping route writes every 3 seconds.
    if $reinstalled; then
      reinstall_streak=$((reinstall_streak + 1))
      if [ "$reinstall_streak" -ge 3 ]; then
        hold_until=$((now + 20))
        log "split routes deleted externally $reinstall_streak times; backing off 20 s"
      fi
    else
      reinstall_streak=0
    fi
  else
    cleanup
    reinstall_streak=0
  fi

  sleep 3
done
