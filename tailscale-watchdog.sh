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
#   3. Happ TUN (169.254.10.*): redirects Happ's covering public IPv4 prefixes
#      onto Tailscale's utun while leaving Happ's default and LAN routes alone.
#
# With INCY TUN, Tailscale MagicDNS is also installed as a high-priority DNS
# service override so INCY's Fake-IP DNS (198.18.0.1) does not win over it.
set -u
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
TS=/opt/homebrew/opt/tailscale/bin/tailscale
SOCKET=/var/run/tailscaled.socket
owned_if=""
owned_routes=""
owned_exit_id=""
owned_happ_routes=""
owned_happ_if=""
owned_happ_gw=""
owned_host_routes=""
owned_host_if=""
owned_scoped_default_if=""
scoped_default_failed_if=""
last_host_sync=0
exit_dns_key="State:/Network/Service/app.tailbar.exit-dns/DNS"
exit_dns_installed=false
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
has_scoped_default() {
  local iface="$1"
  /usr/sbin/netstat -rn -f inet | awk -v iface="$iface" '$1 == "default" && $3 ~ /I/ && $4 == iface {found=1} END {exit !found}'
}
route_default_gw() {
  /sbin/route -n get default 2>/dev/null | awk '/gateway:/ {print $2; exit}'
}
# In direct Wi-Fi/Ethernet mode tailscaled binds its underlay sockets to the
# physical interface. Once 0/1 + 128/1 are routed into Tailscale's utun, those
# bound sockets find the global /1 route (wrong interface) and fail with
# "network is unreachable" unless the physical interface has its own scoped
# default. Add one only while an exit node is active; ordinary apps (unbound
# sockets) still follow 0/1 + 128/1 through Tailscale.
install_scoped_default() {
  local iface="$1" gw="$2"
  [ -n "$iface" ] && [ -n "$gw" ] || return 0
  if [ -n "$owned_scoped_default_if" ] || has_scoped_default "$iface"; then return 0; fi
  if /sbin/route -n add -ifscope "$iface" default "$gw" >/dev/null 2>&1; then
    owned_scoped_default_if="$iface"
    scoped_default_failed_if=""
    log "installed interface-scoped default via $gw ($iface) for tailscaled underlay"
  elif [ "$scoped_default_failed_if" != "$iface" ]; then
    scoped_default_failed_if="$iface"
    log "failed to install interface-scoped default via $gw ($iface)"
  fi
}
prefix_route_if() {
  local dest
  case "$1" in
    1.0.0.0/8) dest=1 ;;
    2.0.0.0/7) dest=2/7 ;;
    4.0.0.0/6) dest=4/6 ;;
    8.0.0.0/5) dest=8/5 ;;
    16.0.0.0/4) dest=16/4 ;;
    32.0.0.0/3) dest=32/3 ;;
    64.0.0.0/2) dest=64/2 ;;
    128.0.0.0/1) dest=128.0/1 ;;
    *) return 1 ;;
  esac
  /usr/sbin/netstat -rn -f inet | awk -v dest="$dest" -v full="$1" '$1 == dest || $1 == full {print $4; exit}'
}
scoped_host_route_if() {
  local ip="$1"
  /usr/sbin/netstat -rn -f inet | awk -v ip="$ip" '($1 == ip || $1 == ip "/32") && $3 ~ /I/ {print $4; exit}'
}
# Collect Tailscale's own IPv4 endpoints (DERP/STUN servers and peer endpoints)
# from the current netmap. Their UDP sockets are bound to the default interface
# (Happ's utun), and redirecting public prefixes to Tailscale's utun would make
# every sendto fail with ENETUNREACH unless these hosts keep a scoped route via
# Happ. Scoped routes (RTF_IFSCOPE) only affect sockets bound to Happ's utun;
# ordinary application traffic still follows the redirected prefixes.
collect_tailscale_endpoints() {
  run_with_timeout 5 "$TS" --socket="$SOCKET" debug netmap 2>/dev/null | awk '
    /"IPv4":/ {
      line = $0
      sub(/^.*"IPv4":[ \t]*"/, "", line)
      sub(/".*$/, "", line)
      if (line ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ &&
          line !~ /^(0\.|127\.|169\.254\.)/) print line
      next
    }
    /"Endpoints":/ {
      if ($0 ~ /\[/ && $0 !~ /\]/) in_ep = 1
      next
    }
    in_ep {
      if ($0 ~ /\]/) { in_ep = 0; next }
      if (match($0, /"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:[0-9]+"/)) {
        s = substr($0, RSTART + 1, RLENGTH - 2)
        sub(/:[0-9]+$/, "", s)
        if (s !~ /^(0\.|127\.|169\.254\.)/) print s
      }
    }
  ' | sort -u
}
sync_tailscale_host_routes() {
  local iface="$1" gw="$2"
  local endpoints current desired old new_list ip added removed
  endpoints="$(collect_tailscale_endpoints || true)"
  [ -n "$endpoints" ] || return 0
  current="$(/usr/sbin/netstat -rn -f inet | awk -v iface="$iface" '$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\/32)?$/ && $3 ~ /I/ && $4 == iface {sub(/\/32$/, "", $1); print $1}')"
  current=" $(echo $current) "
  desired=" $(echo $endpoints) "
  new_list=""
  added=0
  for ip in $endpoints; do
    case "$current" in
      *" $ip "*) new_list="$new_list $ip" ;;
      *)
        if /sbin/route -n add -host -ifscope "$iface" "$ip" "$gw" >/dev/null 2>&1; then
          new_list="$new_list $ip"
          added=$((added + 1))
        fi ;;
    esac
  done
  removed=0
  for ip in $owned_host_routes; do
    case "$desired" in
      *" $ip "*) ;;
      *)
        if [ "$(scoped_host_route_if "$ip" || true)" = "$iface" ]; then
          /sbin/route -n delete -host -ifscope "$iface" "$ip" >/dev/null 2>&1 || true
          removed=$((removed + 1))
        fi ;;
    esac
  done
  owned_host_routes="$new_list"
  owned_host_if="$iface"
  if [ "$added" -gt 0 ] || [ "$removed" -gt 0 ]; then
    log "updated Tailscale endpoint routes via Happ $iface (+$added/-$removed)"
  fi
}
install_exit_dns() {
  if $exit_dns_installed; then return 0; fi
  if /usr/sbin/scutil >/dev/null 2>&1 <<'EOF'
d.init
d.add ServerAddresses * 100.100.100.100
d.add SupplementalMatchDomains * ""
d.add SearchOrder # 50000
set State:/Network/Service/app.tailbar.exit-dns/DNS
EOF
  then
    exit_dns_installed=true
    log "installed exit-node MagicDNS override (100.100.100.100)"
  fi
}
remove_exit_dns() {
  /usr/sbin/scutil >/dev/null 2>&1 <<'EOF'
remove State:/Network/Service/app.tailbar.exit-dns/DNS
EOF
  if $exit_dns_installed; then
    log "removed exit-node MagicDNS override"
  fi
  exit_dns_installed=false
}
cleanup() {
  remove_exit_dns
  for prefix in $owned_happ_routes; do
    if [ -z "$owned_if" ] || [ "$(prefix_route_if "$prefix" || true)" != "$owned_if" ]; then
      continue
    fi
    if [ -n "$owned_happ_if" ] && iface_has_ipv4 "$owned_happ_if"; then
      gw="${owned_happ_gw:-169.254.10.1}"
      if /sbin/route -n change -net "$prefix" "$gw" >/dev/null 2>&1; then
        log "restored $prefix via Happ $gw ($owned_happ_if)"
      else
        /sbin/route -n delete -net "$prefix" >/dev/null 2>&1 || true
        if /sbin/route -n add -net "$prefix" "$gw" >/dev/null 2>&1; then
          log "re-added $prefix via Happ $gw ($owned_happ_if)"
        else
          log "failed to restore $prefix via Happ $gw ($owned_happ_if)"
        fi
      fi
    else
      /sbin/route -n delete -net "$prefix" >/dev/null 2>&1 || true
      log "removed $prefix (Happ interface ${owned_happ_if:-unknown} is gone)"
    fi
  done
  owned_happ_routes=""
  owned_happ_if=""
  owned_happ_gw=""
  for ip in $owned_host_routes; do
    if [ -n "$owned_host_if" ]; then
      /sbin/route -n delete -host -ifscope "$owned_host_if" "$ip" >/dev/null 2>&1 || true
    fi
  done
  if [ -n "$owned_host_routes" ]; then
    log "removed Tailscale endpoint routes via Happ $owned_host_if"
  fi
  owned_host_routes=""
  owned_host_if=""
  last_host_sync=0
  for half in $owned_routes; do
    if [ "$(exact_half_if "$half")" = "$owned_if" ]; then
      /sbin/route -n delete -net "$half" -interface "$owned_if" >/dev/null 2>&1 || true
      log "removed $half via $owned_if"
    fi
  done
  owned_routes=""
  owned_if=""
  owned_exit_id=""
  if [ -n "$owned_scoped_default_if" ]; then
    /sbin/route -n delete -ifscope "$owned_scoped_default_if" default >/dev/null 2>&1 || true
    log "removed interface-scoped default via $owned_scoped_default_if"
    owned_scoped_default_if=""
  fi
  scoped_default_failed_if=""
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
  if [ -n "$owned_happ_if" ] && ! iface_has_ipv4 "$owned_happ_if"; then
    log "owned Happ interface $owned_happ_if is down; cleaning up Happ redirects"
    cleanup
  fi

  # When tailscaled is not running (e.g. Tailbar was quit), stay completely out
  # of the way so Happ/INCY routes are never touched.
  if [ ! -S "$SOCKET" ]; then
    if [ -n "$owned_routes" ] || [ -n "$owned_happ_routes" ] || [ -n "$owned_host_routes" ] || $exit_dns_installed; then cleanup; fi
    unreadable_ticks=0
    missing_default_ticks=0
    reinstall_streak=0
    sleep 2
    continue
  fi

  status=$(run_with_timeout 2 "$TS" --socket="$SOCKET" status --json 2>/dev/null || true)
  state=$(printf '%s' "$status" | field BackendState || true)
  exit_id=$(printf '%s' "$status" | field ExitNodeStatus.ID || true)
  self_ip=$(printf '%s' "$status" | field Self.TailscaleIPs.0 || true)

  if [ -z "$state" ]; then
    unreadable_ticks=$((unreadable_ticks + 1))
    # One unreadable tick can happen during a transient socket hiccup; two in a
    # row means tailscaled is gone or wedged — drop /1 routes to avoid blackhole.
    if [ "$unreadable_ticks" -ge 2 ] && { [ -n "$owned_routes" ] || [ -n "$owned_happ_routes" ] || [ -n "$owned_host_routes" ] || $exit_dns_installed; }; then
      log "tailscaled unreachable for $unreadable_ticks ticks; cleaning up split routes and exit DNS"
      cleanup
    fi
    sleep 1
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
  happ_if=""
  for iface in $(/sbin/ifconfig -l); do
    case "$iface" in utun*)
      if /sbin/ifconfig "$iface" 2>/dev/null | awk '$1=="inet" && $2=="198.18.0.2" {found=1} END {exit !found}'; then
        incy_tun=true
        incy_if="$iface"
      elif /sbin/ifconfig "$iface" 2>/dev/null | awk '$1=="inet" && $2 ~ /^169\.254\.10\./ {found=1} END {exit !found}'; then
        happ_tun=true
        happ_if="$iface"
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
  elif [ "$state" = Running ] && [ -n "$exit_id" ] && [ -n "$ts_if" ] && { $incy_tun || $happ_tun || $direct_uplink_ready; }; then
    if [ -n "$owned_if" ] && [ "$owned_if" != "$ts_if" ]; then
      cleanup
      reinstall_streak=0
    fi
    if [ -n "$owned_happ_if" ] && [ "$owned_happ_if" != "$happ_if" ]; then
      cleanup
      reinstall_streak=0
    fi
    if [ -n "$owned_exit_id" ] && [ "$owned_exit_id" != "$exit_id" ]; then
      reinstall_streak=0
    fi
    had_owned="$owned_routes"
    had_happ_owned="$owned_happ_routes"
    owned_if="$ts_if"
    owned_exit_id="$exit_id"
    reinstalled=false
    if $direct_uplink_ready; then
      install_scoped_default "$default_if" "$(route_default_gw || true)"
    fi
    for half in 0.0.0.0/1 128.0.0.0/1; do
      existing=$(exact_half_if "$half")
      # Never replace another program's more-specific routes.
      if [ -z "$existing" ]; then
        if /sbin/route -n add -net "$half" -interface "$ts_if" >/dev/null 2>&1; then
          case " $had_owned " in *" $half "*) reinstalled=true ;; esac
          case " $owned_routes " in *" $half "*) ;; *) owned_routes="$owned_routes $half" ;; esac
          mode="direct:$default_if"
          if $incy_tun; then mode="incy:$incy_if"; fi
          if $happ_tun; then mode="happ:$happ_if"; fi
          log "installed $half via $ts_if for exit node $exit_id ($mode)"
        fi
      fi
    done
    # With Happ TUN active its 1/8..128/1 routes are more specific than /1
    # and would keep public IPv4 traffic inside Happ. Redirect those routes
    # (only while they still point to Happ's utun) onto Tailscale's utun.
    if $happ_tun; then
      for prefix in 1.0.0.0/8 2.0.0.0/7 4.0.0.0/6 8.0.0.0/5 16.0.0.0/4 32.0.0.0/3 64.0.0.0/2 128.0.0.0/1; do
        cur_if="$(prefix_route_if "$prefix" || true)"
        if [ "$cur_if" = "$happ_if" ]; then
          changed=false
          if /sbin/route -n change -net "$prefix" -interface "$ts_if" >/dev/null 2>&1; then
            changed=true
          else
            /sbin/route -n delete -net "$prefix" >/dev/null 2>&1 || true
            if /sbin/route -n add -net "$prefix" -interface "$ts_if" >/dev/null 2>&1; then
              changed=true
            fi
          fi
          if $changed; then
            case " $had_happ_owned " in *" $prefix "*) reinstalled=true ;; esac
            case " $owned_happ_routes " in *" $prefix "*) ;; *) owned_happ_routes="$owned_happ_routes $prefix" ;; esac
            owned_happ_if="$happ_if"
            owned_happ_gw="169.254.10.1"
            log "redirected $prefix via $ts_if for exit node $exit_id (happ:$happ_if)"
          fi
        fi
      done
      # Keep tailscaled's own UDP sockets (which are bound to Happ's utun as
      # the default interface) working after the public prefixes moved to
      # Tailscale's utun. Only scoped host routes on Happ's utun are added, so
      # regular app traffic still follows the redirected prefixes.
      if [ "$owned_host_if" != "$happ_if" ] || [ "$last_host_sync" -eq 0 ] || [ $((now - last_host_sync)) -ge 10 ]; then
        sync_tailscale_host_routes "$happ_if" "${owned_happ_gw:-169.254.10.1}"
        last_host_sync=$now
      fi
    fi
    # Keep Tailscale MagicDNS above INCY's Fake-IP resolver (198.18.0.1)
    # while an exit node is active on INCY TUN.
    if $incy_tun; then
      install_exit_dns
    elif $exit_dns_installed; then
      remove_exit_dns
    fi
    # If another client or configd keeps deleting/rewriting our routes, back
    # off instead of tight-looping route writes every 3 seconds.
    if $reinstalled; then
      reinstall_streak=$((reinstall_streak + 1))
      if [ "$reinstall_streak" -ge 3 ]; then
        hold_until=$((now + 20))
        log "split routes rewritten externally $reinstall_streak times; backing off 20 s"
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

  if [ "$state" = "Running" ] || [ "$state" = "Starting" ] || \
     [ -n "$owned_routes" ] || [ -n "$owned_happ_routes" ] || [ -n "$owned_host_routes" ]; then
    sleep 1
  else
    sleep 3
  fi
done
