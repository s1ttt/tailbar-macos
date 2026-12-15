#!/bin/bash
# On macOS, Homebrew tailscaled's BSD userspace router cannot reliably override
# an existing default route (either Wi-Fi/Ethernet or INCY TUN) and can delete
# the physical default route when clearing an exit node.
#
# Installing more-specific IPv4 halves (0.0.0.0/1 and 128.0.0.0/1) via
# Tailscale's utun interface lets a selected exit node carry public IPv4
# traffic cleanly in two modes:
#   1. Direct Wi-Fi/Ethernet (no Happ/INCY TUN): keeps the physical default
#      route intact so tailscaled binds its underlay sockets via IP_BOUND_IF
#      to en0/Ethernet without routing loops.
#   2. INCY TUN (198.18.0.2): preserves INCY's underlay route to its server.
#
# Happ TUN (169.254.10.*) is left untouched so its routes are never clobbered.
set -u
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
TS=/opt/homebrew/opt/tailscale/bin/tailscale
SOCKET=/var/run/tailscaled.socket
owned_if=""
owned_routes=""
owned_exit_id=""
saved_uplink_gw=""
saved_uplink_if=""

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
physical_default_info() {
  /usr/sbin/netstat -rn -f inet | awk '
    $1 == "default" && $4 !~ /^utun/ && $2 ~ /^[0-9.]+$/ {
      if ($3 !~ /I/) { unscoped = $2 " " $4 }
      else if (!scoped) { scoped = $2 " " $4 }
    }
    END {
      if (unscoped) print unscoped
      else if (scoped) print scoped
    }'
}
scutil_uplink_info() {
  /usr/sbin/scutil <<'EOF' 2>/dev/null | awk '
    /Router :/ { gw = $3 }
    /PrimaryInterface :/ { iface = $3 }
    END { if (gw ~ /^[0-9.]+$/ && iface != "" && iface !~ /^utun/) print gw, iface }
  '
show State:/Network/Global/IPv4
EOF
}
restore_physical_default() {
  local gw="" iface=""
  read -r gw iface <<EOF
$(physical_default_info)
EOF
  if [ -z "${gw:-}" ] || [ -z "${iface:-}" ]; then
    read -r gw iface <<EOF
$(scutil_uplink_info)
EOF
  fi
  if [ -z "${gw:-}" ] || [ -z "${iface:-}" ]; then
    gw="$saved_uplink_gw"
    iface="$saved_uplink_if"
  fi
  if [ -n "${gw:-}" ] && [ -n "${iface:-}" ] && iface_has_ipv4 "$iface"; then
    if /sbin/route -n add default "$gw" >/dev/null 2>&1; then
      log "restored missing default route via $gw ($iface)"
      return 0
    fi
  fi
  return 1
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
  # Ticks are 3 s apart; a long gap means the Mac slept. Drop /1 routes on wake
  # and let the physical link and any client VPN settle before re-adding.
  if [ $((now - last_tick)) -gt 30 ]; then
    cleanup
    hold_until=$((now + 20))
    missing_default_ticks=0
    reinstall_streak=0
    log "wake detected; split routes held for 20 s"
  fi
  last_tick=$now

  # Remember the current physical uplink gateway whenever it is visible so we
  # can recover even if tailscaled deletes the unscoped default on teardown.
  read -r cur_gw cur_if <<EOF
$(physical_default_info)
EOF
  if [ -n "${cur_gw:-}" ] && [ -n "${cur_if:-}" ] && iface_has_ipv4 "$cur_if"; then
    saved_uplink_gw="$cur_gw"
    saved_uplink_if="$cur_if"
  fi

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

  default_if="$(route_if default)"

  # Tailscale's exit-node router can install 198.18.0.0/16 through its own utun
  # (overlapping INCY's fake-IP & DNS subnet 198.18.0.1/16), breaking macOS DNS
  # on 198.18.0.1 and leaking INCY fake-IPs into Tailscale. Keep 198.18.0.0/16
  # pinned to INCY's active utun whenever INCY TUN is up.
  if $incy_tun; then
    incy_subnet_if="$(route_if 198.18.0.1)"
    if [ "$incy_subnet_if" != "$incy_if" ]; then
      if /sbin/route -n change -net 198.18.0.0/16 -interface "$incy_if" >/dev/null 2>&1; then
        log "pinned 198.18.0.0/16 to INCY $incy_if (was ${incy_subnet_if:-none})"
      else
        /sbin/route -n delete -net 198.18.0.0/16 >/dev/null 2>&1 || true
        if /sbin/route -n add -net 198.18.0.0/16 -interface "$incy_if" >/dev/null 2>&1; then
          log "re-added 198.18.0.0/16 via INCY $incy_if (was ${incy_subnet_if:-none})"
        fi
      fi
    fi
  fi

  # Debounce missing default-route restoration (2 ticks = ~6 s) so we never
  # race with Happ/INCY mid-reconnect when they briefly delete and re-add /0.
  if [ -z "$default_if" ]; then
    missing_default_ticks=$((missing_default_ticks + 1))
  else
    missing_default_ticks=0
  fi

  if [ "$missing_default_ticks" -ge 2 ]; then
    if $incy_tun; then
      if /sbin/route -n add default -interface "$incy_if" >/dev/null 2>&1; then
        log "restored missing default route via INCY $incy_if"
        missing_default_ticks=0
        default_if="$incy_if"
      fi
    elif ! $happ_tun; then
      if restore_physical_default; then
        missing_default_ticks=0
        default_if="$(route_if default)"
      fi
    fi
  fi

  # Direct Wi-Fi/Ethernet exit-node mode requires a live physical default route
  # so tailscaled's IP_BOUND_IF sockets stay on the physical NIC (no loop).
  direct_uplink_ready=false
  if ! $incy_tun && ! $happ_tun && [ -n "$default_if" ]; then
    case "$default_if" in
      utun*) ;;
      *)
        if iface_has_ipv4 "$default_if"; then
          direct_uplink_ready=true
        fi ;;
    esac
  fi

  if [ "$now" -lt "$hold_until" ]; then
    :
  elif [ "$state" = Running ] && [ -n "$exit_id" ] && [ -n "$ts_if" ] && { $incy_tun || $direct_uplink_ready; }; then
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
          mode="direct:$default_if"
          if $incy_tun; then mode="incy:$incy_if"; fi
          log "installed $half via $ts_if for exit node $exit_id ($mode)"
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
    was_active=false
    if [ -n "$owned_routes" ]; then was_active=true; fi
    cleanup
    reinstall_streak=0
    # Clearing an exit node in Homebrew tailscaled can immediately wipe en0's
    # default route (tailscale#21395). Restore it right away on teardown.
    if $was_active && ! $incy_tun && ! $happ_tun && [ -z "$(route_if default)" ]; then
      restore_physical_default || true
    fi
  fi

  sleep 3
done
