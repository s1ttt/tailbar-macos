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
saved_uplink_subnet=""
owned_subnet_routes=""
owned_subnet_if=""
owned_subnet_cidr=""
owned_subnet_gw_route=""
owned_subnet_gw_if=""
prev_state=""
prev_socket_present=false
lan_restore_grace=0

# Xray outer-tunnel coordination (PR7). The helper writes state.json; this
# watchdog owns routes for Xray TUN + Tailscale utun and the routes-ready
# heartbeat marker read by tailscaled-wrapper.sh / the guard.
XRAY_STATE_DIR="${TAILBAR_XRAY_STATE_DIR:-/Library/Application Support/Tailbar/xray}"
XRAY_STATE_FILE="$XRAY_STATE_DIR/state.json"
XRAY_MARKER_FILE="$XRAY_STATE_DIR/routes-ready.json"
XRAY_STALE_FILE="$XRAY_STATE_DIR/stale-state.json"
XRAY_PREFIXES4="1.0.0.0/8 2.0.0.0/7 4.0.0.0/6 8.0.0.0/5 16.0.0.0/4 32.0.0.0/3 64.0.0.0/2 128.0.0.0/1"
xray_enabled=false
xray_state=""
xray_was_active=false
xray_tun=""
xray_gw4=""
xray_gw6=""
xray_tun_first_seen=0
owned_xray_default_if=""
owned_xray_scoped_default_if=""
xray_scoped_default_failed_if=""
owned_xray_host_routes=""
owned_xray_host_if=""
owned_xray_gw=""
owned_xray_redirected=""
owned_xray_redirected_if=""
owned_xray_exit_halves=""
owned_xray_exit_if=""
owned_xray_scoped_physical_if=""
owned_xray_tailnet6_added=""
removed_incy_default_if=""
removed_happ_default_if=""
xray_conflict_routes_removed=false
xray_conflicted_happ_if=""
xray_conflicted_incy_if=""
xray_conflict_log=0
last_xray_host_sync=0
xray_ts_if_cached=""
xray_ts_state_cached=""
xray_exit_id_cached=""
xray_primary_routes_cached=""
xray_route_all_cached=""
xray_exit_allow_lan_cached=""
xray_unreadable_ticks=0
xray_reinstall_streak=0
xray_now=0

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
netstat_inet() { /usr/sbin/netstat -rn -f inet 2>/dev/null; }
route_cmd() { /sbin/route -n "$@"; }
route_if() { /sbin/route -n get "$1" 2>/dev/null | awk '/interface:/{print $2}'; }
iface_has_ipv4() {
  [ -n "$1" ] || return 1
  ifconfig "$1" 2>/dev/null | awk '$1=="inet" {found=1} END {exit !found}'
}
# Print the network address and prefix length of the first IPv4 address on an
# interface, e.g. `192.168.1.50 netmask 0xffffff00` -> `192.168.1.0/24`.
iface_ipv4_cidr() {
  local iface="${1:-}"
  [ -n "$iface" ] || return 1
  ifconfig "$iface" 2>/dev/null | awk '
    function hexval(c,   v) {
      v = index("0123456789abcdef", tolower(c))
      return v - 1
    }
    function decbits(n,   b, i) {
      b = ""
      for (i = 7; i >= 0; i--) b = b ((int(n / (2 ^ i)) % 2) ? "1" : "0")
      return b
    }
    function netmask_bits(mask,   bits, i, c, h, m) {
      bits = ""
      if (mask ~ /^0[xX][0-9a-fA-F]+$/) {
        m = tolower(substr(mask, 3))
        if (length(m) > 8) return ""
        while (length(m) < 8) m = "0" m
        for (i = 1; i <= 8; i++) {
          c = substr(m, i, 1)
          h = hexval(c)
          if (h < 0) return ""
          bits = bits substr("0000000100100011010001010110011110001001101010111100110111101111", h * 4 + 1, 4)
        }
        return bits
      }
      if (mask ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) {
        split(mask, m, ".")
        for (i = 1; i <= 4; i++) {
          if (m[i] + 0 > 255) return ""
          bits = bits decbits(m[i] + 0)
        }
        return bits
      }
      return ""
    }
    $1 == "inet" {
      ip = $2
      mask = ""
      if ($3 == "netmask") mask = $4
      else if ($3 == "-->" && $5 == "netmask") mask = $6
      if (ip !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ || mask == "") next
      split(ip, o, ".")
      for (i = 1; i <= 4; i++) {
        if (o[i] + 0 > 255) next
      }
      bits = netmask_bits(mask)
      if (length(bits) != 32) next
      prefix = 0
      for (i = 1; i <= 32; i++) {
        if (substr(bits, i, 1) == "1") prefix++
        else break
      }
      ipnum = ((o[1] * 256 + o[2]) * 256 + o[3]) * 256 + o[4]
      size = 2 ^ (32 - prefix)
      net = int(ipnum / size) * size
      printf "%d.%d.%d.%d/%d\n", int(net / 16777216) % 256, int(net / 65536) % 256, int(net / 256) % 256, net % 256, prefix
      found = 1
      exit
    }
    END { exit !found }
  '
}
# List destination forms BSD netstat may print for a CIDR: full CIDR, canonical
# network CIDR, shortened octet form (`192.168.1`, `10`), and shortened with
# prefix (`172.20.10/28`, `192.168.68/22`).
cidr_route_destinations() {
  local cidr="${1:-}"
  [ -n "$cidr" ] || return 1
  awk -v cidr="$cidr" '
    BEGIN {
      if (cidr !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+$/) exit 1
      split(cidr, parts, "/")
      ip = parts[1]
      prefix = parts[2] + 0
      if (prefix < 0 || prefix > 32) exit 1
      split(ip, o, ".")
      for (i = 1; i <= 4; i++) if (o[i] + 0 > 255) exit 1
      ipnum = ((o[1] * 256 + o[2]) * 256 + o[3]) * 256 + o[4]
      size = 2 ^ (32 - prefix)
      net = int(ipnum / size) * size
      netip = sprintf("%d.%d.%d.%d", int(net / 16777216) % 256, int(net / 65536) % 256, int(net / 256) % 256, net % 256)
      short = netip
      sub(/(\.0)+$/, "", short)
      print cidr
      print netip "/" prefix
      print short "/" prefix
      if (prefix % 8 == 0) print short
    }
  '
}
# True when `netstat -rn -f inet` contains a connected/up subnet route for CIDR
# on the expected interface.
has_connected_subnet_route() {
  local cidr="${1:-}" iface="${2:-}" dests
  [ -n "$cidr" ] && [ -n "$iface" ] || return 1
  dests="$(cidr_route_destinations "$cidr" | tr '\n' ' ')" || return 1
  [ -n "$dests" ] || return 1
  netstat_inet | awk -v dests="$dests" -v iface="$iface" '
    BEGIN {
      n = split(dests, a, " ")
      for (i = 1; i <= n; i++) if (a[i] != "") ok[a[i]] = 1
    }
    ($1 in ok) && $4 == iface && ($3 ~ /C/ || $3 ~ /U/) { found = 1; exit }
    END { exit !found }
  '
}
# Restore the physical uplink's connected LAN subnet route if Homebrew
# tailscaled deleted it while tearing down an exit node or advertised route.
restore_physical_lan_route() {
  local cidr="${1:-}" iface="${2:-}"
  [ -n "$cidr" ] && [ -n "$iface" ] || return 0
  iface_has_ipv4 "$iface" || return 0
  if has_connected_subnet_route "$cidr" "$iface"; then return 0; fi
  if route_cmd add -net "$cidr" -interface "$iface" -cloning >/dev/null 2>&1; then
    log "restored missing local LAN route $cidr via $iface"
    return 0
  fi
  if route_cmd add -net "$cidr" -interface "$iface" >/dev/null 2>&1; then
    log "restored missing local LAN route $cidr via $iface"
    return 0
  fi
  return 1
}
# Normalize a valid IPv4 CIDR to its network base address, e.g.
# 192.168.1.145/24 -> 192.168.1.0/24. Returns non-zero for anything else.
ipv4_cidr_canonical() {
  local cidr="${1:-}"
  [ -n "$cidr" ] || return 1
  awk -v cidr="$cidr" '
    function ipstr(n) {
      return sprintf("%d.%d.%d.%d", int(n / 16777216) % 256, int(n / 65536) % 256, int(n / 256) % 256, n % 256)
    }
    BEGIN {
      if (cidr !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+$/) exit 1
      split(cidr, parts, "/")
      if (parts[2] !~ /^[0-9]+$/ || length(parts[2]) > 2) exit 1
      prefix = parts[2] + 0
      if (prefix < 0 || prefix > 32) exit 1
      if (split(parts[1], o, ".") != 4) exit 1
      for (i = 1; i <= 4; i++) {
        if (o[i] !~ /^[0-9]+$/ || length(o[i]) > 3 || o[i] + 0 > 255) exit 1
      }
      ipnum = ((o[1] * 256 + o[2]) * 256 + o[3]) * 256 + o[4]
      size = 2 ^ (32 - prefix)
      net = int(ipnum / size) * size
      printf "%s/%d\n", ipstr(net), prefix
    }
  '
}

# Pure IPv4 CIDR splitter: print the two halves at prefix+1, normalized to
# their network base addresses. Accepts prefixes 1..31 only.
cidr_split_halves() {
  local cidr="${1:-}"
  [ -n "$cidr" ] || return 1
  awk -v cidr="$cidr" '
    function ipstr(n) {
      return sprintf("%d.%d.%d.%d", int(n / 16777216) % 256, int(n / 65536) % 256, int(n / 256) % 256, n % 256)
    }
    BEGIN {
      if (cidr !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+$/) exit 1
      split(cidr, parts, "/")
      if (parts[2] !~ /^[0-9]+$/ || length(parts[2]) > 2) exit 1
      prefix = parts[2] + 0
      if (prefix < 1 || prefix > 31) exit 1
      if (split(parts[1], o, ".") != 4) exit 1
      for (i = 1; i <= 4; i++) {
        if (o[i] !~ /^[0-9]+$/ || length(o[i]) > 3 || o[i] + 0 > 255) exit 1
      }
      ipnum = ((o[1] * 256 + o[2]) * 256 + o[3]) * 256 + o[4]
      size = 2 ^ (32 - prefix)
      net = int(ipnum / size) * size
      halfsize = 2 ^ (31 - prefix)
      printf "%s/%d\n%s/%d\n", ipstr(net), prefix + 1, ipstr(net + halfsize), prefix + 1
    }
  '
}

# Interface currently owning an arbitrary IPv4 CIDR route, or empty.
route_cidr_if() {
  local cidr="${1:-}" dests
  [ -n "$cidr" ] || return 1
  if ! dests="$(cidr_route_destinations "$cidr")"; then return 1; fi
  dests="$(printf '%s\n' "$dests" | tr '\n' ' ')"
  netstat_inet | awk -v dests="$dests" '
    BEGIN {
      n = split(dests, a, " ")
      for (i = 1; i <= n; i++) if (a[i] != "") ok[a[i]] = 1
    }
    ($1 in ok) && $4 != "" { print $4; found = 1; exit }
    END { exit !found }
  '
}

# True when the exact host route (ip or ip/32) exists on iface.
host_route_on_if() {
  local ip="${1:-}" iface="${2:-}"
  [ -n "$ip" ] && [ -n "$iface" ] || return 1
  netstat_inet | awk -v ip="$ip" -v iface="$iface" '
    ($1 == ip || $1 == ip "/32") && $4 == iface { found = 1; exit }
    END { exit !found }
  '
}

# Extract unique-ish IPv4 CIDRs advertised as PrimaryRoutes by online peers
# from a `tailscale status --json` payload on stdin.
status_primary_routes_ipv4() {
  local json keys key online count i route canonical
  json="$(cat)"
  [ -n "$json" ] || return 0
  keys="$(printf '%s' "$json" | /usr/bin/plutil -extract Peer raw -o - - 2>/dev/null || true)"
  [ -n "$keys" ] || return 0
  for key in $keys; do
    online="$(printf '%s' "$json" | /usr/bin/plutil -extract "Peer.$key.Online" raw -o - - 2>/dev/null || true)"
    [ "$online" = "true" ] || continue
    count="$(printf '%s' "$json" | /usr/bin/plutil -extract "Peer.$key.PrimaryRoutes" raw -o - - 2>/dev/null || true)"
    case "$count" in ''|*[!0-9]*) continue ;; esac
    i=0
    while [ "$i" -lt "$count" ]; do
      route="$(printf '%s' "$json" | /usr/bin/plutil -extract "Peer.$key.PrimaryRoutes.$i" raw -o - - 2>/dev/null || true)"
      canonical="$(ipv4_cidr_canonical "$route" 2>/dev/null || true)"
      if [ -n "$canonical" ]; then
        printf '%s\n' "$canonical"
      fi
      i=$((i + 1))
    done
  done
}

cleanup_colliding_subnet_routes() {
  local half cur_if
  for half in $owned_subnet_routes; do
    cur_if="$(route_cidr_if "$half" || true)"
    if [ -n "$owned_subnet_if" ] && [ "$cur_if" = "$owned_subnet_if" ]; then
      route_cmd delete -net "$half" -interface "$owned_subnet_if" >/dev/null 2>&1 \
        || route_cmd delete -net "$half" >/dev/null 2>&1 || true
      log "removed colliding subnet split $half via $owned_subnet_if"
    fi
  done
  if [ -n "$owned_subnet_gw_route" ]; then
    if [ -n "$owned_subnet_gw_if" ] && host_route_on_if "$owned_subnet_gw_route" "$owned_subnet_gw_if"; then
      if route_cmd delete -host "$owned_subnet_gw_route" >/dev/null 2>&1 \
        || route_cmd delete -host "$owned_subnet_gw_route" -interface "$owned_subnet_gw_if" >/dev/null 2>&1 \
        || route_cmd delete -net "$owned_subnet_gw_route/32" >/dev/null 2>&1; then
        log "removed watchdog-added gateway route $owned_subnet_gw_route/32 on $owned_subnet_gw_if"
      fi
    fi
  fi
  owned_subnet_routes=""
  owned_subnet_if=""
  owned_subnet_cidr=""
  owned_subnet_gw_route=""
  owned_subnet_gw_if=""
}

# When a subnet router advertises the same IPv4 subnet as the local physical
# LAN, tailscaled cannot replace the physical /24 route with its utun route.
# Install the two /25 halves via the Tailscale utun while pinning the local
# gateway /32 route on the physical uplink (so underlay + gateway stay alive).
# The physical /24 route is never deleted; removing the halves restores normal
# LAN routing immediately.
sync_colliding_subnet_routes() {
  local ts_if="${1:-}" primary_routes="${2:-}" route_all="${3:-false}" exit_allow_lan="${4:-false}" state="${5:-}"
  local is_utun=false eligible=false subnet_match=false canonical_subnet="" r canonical_r
  local halves half cur_if

  canonical_subnet="$(ipv4_cidr_canonical "${saved_uplink_subnet:-}" || true)"
  if [ -n "$owned_subnet_routes" ] || [ -n "$owned_subnet_gw_route" ] || [ -n "$owned_subnet_if" ]; then
    if [ "$state" != "Running" ] || [ "$route_all" != "true" ] || [ "$exit_allow_lan" != "false" ] || \
       { [ -n "$ts_if" ] && [ -n "$owned_subnet_if" ] && [ "$owned_subnet_if" != "$ts_if" ]; } || \
       { [ -n "$owned_subnet_cidr" ] && [ "$owned_subnet_cidr" != "$canonical_subnet" ]; }; then
      cleanup_colliding_subnet_routes
    fi
  fi

  case "$ts_if" in utun*) is_utun=true ;; esac
  if [ "$state" = "Running" ] && [ "$route_all" = "true" ] && [ "$exit_allow_lan" = "false" ] && \
     $is_utun && [ -n "$ts_if" ] && [ -n "$saved_uplink_if" ] && [ -n "$saved_uplink_gw" ] && \
     [ -n "$saved_uplink_subnet" ] && iface_has_ipv4 "$ts_if" && iface_has_ipv4 "$saved_uplink_if"; then
    if [ -n "$canonical_subnet" ]; then
      for r in $primary_routes; do
        canonical_r="$(ipv4_cidr_canonical "$r" || true)"
        if [ -n "$canonical_r" ] && [ "$canonical_r" = "$canonical_subnet" ]; then
          subnet_match=true
          break
        fi
      done
    fi
    if $subnet_match && cidr_split_halves "$canonical_subnet" >/dev/null 2>&1; then
      eligible=true
    fi
  fi

  if ! $eligible; then
    cleanup_colliding_subnet_routes
    return 0
  fi

  # Gateway safety guard: never install the /25 halves unless the physical
  # gateway has a /32 host route on the physical uplink (add one if missing and
  # remember that we own it so we can remove only our own /32 on cleanup).
  if ! host_route_on_if "$saved_uplink_gw" "$saved_uplink_if"; then
    route_cmd add -host "$saved_uplink_gw" -interface "$saved_uplink_if" >/dev/null 2>&1 || true
    if ! host_route_on_if "$saved_uplink_gw" "$saved_uplink_if"; then
      log "colliding subnet split aborted: gateway $saved_uplink_gw is not pinned on $saved_uplink_if"
      cleanup_colliding_subnet_routes
      return 1
    fi
    owned_subnet_gw_route="$saved_uplink_gw"
    owned_subnet_gw_if="$saved_uplink_if"
    log "pinned local gateway $saved_uplink_gw/32 on $saved_uplink_if for colliding subnet split"
  fi

  owned_subnet_if="$ts_if"
  owned_subnet_cidr="$canonical_subnet"
  halves="$(cidr_split_halves "$canonical_subnet")" || { cleanup_colliding_subnet_routes; return 1; }
  for half in $halves; do
    cur_if="$(route_cidr_if "$half" || true)"
    if [ "$cur_if" = "$ts_if" ]; then
      case " $owned_subnet_routes " in
        *" $half "*) ;;
        *) owned_subnet_routes="$owned_subnet_routes $half" ;;
      esac
    elif [ -z "$cur_if" ]; then
      if route_cmd add -net "$half" -interface "$ts_if" >/dev/null 2>&1; then
        if [ "$(route_cidr_if "$half" || true)" = "$ts_if" ]; then
          case " $owned_subnet_routes " in
            *" $half "*) ;;
            *) owned_subnet_routes="$owned_subnet_routes $half" ;;
          esac
          log "installed colliding subnet split $half via $ts_if (gateway $saved_uplink_gw pinned on $saved_uplink_if)"
        fi
      fi
    fi
  done
  return 0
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
# Pure parser for `netstat -rn -f inet`: print the interface of the exact
# IPv4 /1 route, or return 1 when no such route exists. macOS prints the
# 0.0.0.0/1 destination as `0/1` (or sometimes `0.0.0.0/1`), while the /0
# default route is printed as `default`; never treat `default` as a /1 half.
half_route_if_from_netstat() {
  local half="${1:-}" d1 d2
  case "$half" in
    0.0.0.0/1) d1="0/1"; d2="0.0.0.0/1" ;;
    128.0.0.0/1) d1="128.0/1"; d2="128.0.0.0/1" ;;
    *) return 1 ;;
  esac
  awk -v d1="$d1" -v d2="$d2" '
    ($1 == d1 || $1 == d2) && $4 != "" { print $4; found = 1; exit }
    END { exit !found }
  '
}
exact_half_if() {
  local iface
  case "$1" in
    0.0.0.0/1|128.0.0.0/1) ;;
    *) return 1 ;;
  esac
  iface="$(netstat_inet | half_route_if_from_netstat "$1")" || return 1
  [ -n "$iface" ] || return 1
  printf '%s\n' "$iface"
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
  netstat_inet | awk -v dest="$dest" -v full="$1" '$1 == dest || $1 == full {print $4; exit}'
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
cleanup_legacy() {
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

# ============================================================================
# Xray outer tunnel routing / fail-closed coordination (PR7)
# ============================================================================

xray_state_field() {
  /usr/bin/plutil -extract "$1" raw -o - "$XRAY_STATE_FILE" 2>/dev/null
}

read_xray_state() {
  xray_enabled=false
  xray_state=""
  xray_gw4=""
  xray_gw6=""
  if [ -f "$XRAY_STATE_FILE" ]; then
    local enabled st gw4 gw6
    enabled="$(xray_state_field enabled || true)"
    st="$(xray_state_field state || true)"
    xray_state="$st"
    if [ "$enabled" = "true" ] && [ "$st" != "disabled" ] && [ -n "$st" ]; then
      xray_enabled=true
    fi
    gw4="$(/usr/bin/plutil -extract tun.ipv4Gateways.0 raw -o - "$XRAY_STATE_FILE" 2>/dev/null || true)"
    gw6="$(/usr/bin/plutil -extract tun.ipv6Gateways.0 raw -o - "$XRAY_STATE_FILE" 2>/dev/null || true)"
    xray_gw4="$gw4"
    xray_gw6="$gw6"
  fi
}

strip_cidr() {
  printf '%s' "${1%%/*}"
}

next_ipv4_addr() {
  local a b c d
  local IFS=.
  set -- $1
  [ $# -eq 4 ] || return 1
  a="$1"; b="$2"; c="$3"; d="$4"
  d=$((d + 1))
  if [ "$d" -ge 256 ]; then d=0; c=$((c + 1)); fi
  if [ "$c" -ge 256 ]; then c=0; b=$((b + 1)); fi
  if [ "$b" -ge 256 ]; then b=0; a=$((a + 1)); fi
  echo "$a.$b.$c.$d"
}

detect_xray_tun_with_gateways() {
  local raw_gw4="${1:-}" raw_gw6="${2:-}"
  local gw4_addr gw6_addr local4 lc_gw6 iface info token lc
  if [ -z "$raw_gw4" ] && [ -z "$raw_gw6" ]; then
    raw_gw4="172.19.0.1/30"
    raw_gw6="fdfe:dcba:9876::1/126"
  fi
  gw4_addr="$(strip_cidr "$raw_gw4")"
  gw6_addr="$(strip_cidr "$raw_gw6")"
  local4=""
  if [ -n "$gw4_addr" ]; then local4="$(next_ipv4_addr "$gw4_addr" || true)"; fi
  lc_gw6="$(printf '%s' "$gw6_addr" | tr 'A-F' 'a-f')"
  for iface in $(/sbin/ifconfig -l); do
    case "$iface" in utun*) ;; *) continue ;; esac
    info="$(/sbin/ifconfig "$iface" 2>/dev/null || true)"
    [ -n "$info" ] || continue
    token="$(printf '%s\n' "$info" | awk -v gw4="$gw4_addr" -v local4="$local4" -v gw6="$lc_gw6" '
      ($1 == "inet" || $1 == "inet6") {
        for (i = 2; i <= NF; i++) {
          t = $i
          if (t == "-->" || t == "netmask" || t == "prefixlen") continue
          sub(/%[^ ]+$/, "", t)
          sub(/\/[0-9]+$/, "", t)
          t = tolower(t)
          if ((gw4 != "" && t == gw4) || (local4 != "" && t == local4) || (gw6 != "" && t == gw6)) {
            print "match"; exit
          }
        }
      }')"
    if [ "$token" = "match" ]; then
      echo "$iface"
      return 0
    fi
  done
  return 1
}

detect_xray_tun() {
  detect_xray_tun_with_gateways "$xray_gw4" "$xray_gw6"
}

detect_client_tuns_xray() {
  happ_tun=false
  happ_if=""
  incy_tun=false
  incy_if=""
  local iface
  for iface in $(/sbin/ifconfig -l); do
    case "$iface" in
      utun*)
        if /sbin/ifconfig "$iface" 2>/dev/null | awk '$1=="inet" && $2=="198.18.0.2" {found=1} END {exit !found}'; then
          incy_tun=true
          incy_if="$iface"
        elif /sbin/ifconfig "$iface" 2>/dev/null | awk '$1=="inet" && $2 ~ /^169\.254\.10\./ {found=1} END {exit !found}'; then
          happ_tun=true
          happ_if="$iface"
        fi ;;
    esac
  done
}

physical_unscoped_default_exists() {
  /usr/sbin/netstat -rn -f inet | awk '
    $1 == "default" && $2 ~ /^[0-9.]+$/ && $3 !~ /I/ && $4 !~ /^utun/ {found=1}
    END {exit !found}'
}

unscoped_default_via_if() {
  # macOS reports routes installed with `-interface` as interface-scoped
  # (I flag) even when they serve as the tunnel default; accept either form
  # to avoid re-adding the default route on every watchdog tick.
  /usr/sbin/netstat -rn -f inet | awk -v iface="$1" '
    $1 == "default" && $4 == iface {found=1}
    END {exit !found}'
}

delete_default_via_if() {
  local iface="$1"
  /sbin/route -n delete default -interface "$iface" >/dev/null 2>&1 \
    || /sbin/route -n delete -net default -interface "$iface" >/dev/null 2>&1
}

route_prefix_if() {
  case "$1" in
    0.0.0.0/1|128.0.0.0/1) exact_half_if "$1" ;;
    *) prefix_route_if "$1" ;;
  esac
}

route_reconcile_action() {
  local existing="${1:-}" desired="${2:-}"
  if [ -n "$desired" ] && [ "$existing" = "$desired" ]; then
    echo none
  elif [ -n "$existing" ]; then
    echo replace
  else
    echo add
  fi
}

set_route_prefix_if() {
  local prefix="$1" iface="$2"
  local existing action
  [ -n "$prefix" ] && [ -n "$iface" ] || return 1
  existing="$(route_prefix_if "$prefix" || true)"
  action="$(route_reconcile_action "$existing" "$iface")"
  case "$action" in
    none)
      return 0
      ;;
    replace)
      # The exact route exists on another interface. Try an in-place change
      # and verify it actually moved the exact route; on macOS `route change`
      # can return success without changing the intended prefix.
      if route_cmd change -net "$prefix" -interface "$iface" >/dev/null 2>&1; then
        if [ "$(route_prefix_if "$prefix" || true)" = "$iface" ]; then
          return 0
        fi
      fi
      route_cmd delete -net "$prefix" -interface "$existing" >/dev/null 2>&1 \
        || route_cmd delete -net "$prefix" >/dev/null 2>&1 || true
      ;;
    add)
      # Do not call `route change` when no exact route exists: for
      # 0.0.0.0/1 macOS can match the /0 default route and report success
      # without creating a real /1 route.
      ;;
    *)
      return 1
      ;;
  esac
  route_cmd add -net "$prefix" -interface "$iface" >/dev/null 2>&1 || true
  [ "$(route_prefix_if "$prefix" || true)" = "$iface" ]
}

set_route_prefix_gateway() {
  local prefix="$1" gw="$2" iface="$3"
  if [ -n "$gw" ] && /sbin/route -n change -net "$prefix" "$gw" >/dev/null 2>&1; then
    return 0
  fi
  /sbin/route -n delete -net "$prefix" >/dev/null 2>&1 || true
  if [ -n "$gw" ]; then
    /sbin/route -n add -net "$prefix" "$gw" >/dev/null 2>&1
  else
    /sbin/route -n add -net "$prefix" -interface "$iface" >/dev/null 2>&1
  fi
}

write_xray_marker() {
  local iface="$1" ts="$2" tmp
  tmp="$XRAY_MARKER_FILE.tmp.$$"
  (
    umask 077
    mkdir -p "$XRAY_STATE_DIR" 2>/dev/null || true
    printf '{"version":1,"xrayInterface":"%s","updatedAt":%s}\n' "$iface" "$ts" > "$tmp"
  ) 2>/dev/null || return 1
  mv -f "$tmp" "$XRAY_MARKER_FILE" 2>/dev/null || { rm -f "$tmp" 2>/dev/null || true; return 1; }
  chmod 600 "$XRAY_MARKER_FILE" 2>/dev/null || true
  return 0
}

remove_conflicting_tun_routes() {
  local prefix cur_if iff now
  now=$(date +%s)
  if $happ_tun || $incy_tun; then
    if [ $((now - xray_conflict_log)) -ge 60 ]; then
      xray_conflict_log=$now
      log "xray/client TUN conflict: Happ=${happ_if:-none} INCY=${incy_if:-none}; Xray outer has priority"
    fi
  fi
  for prefix in $XRAY_PREFIXES4; do
    cur_if="$(prefix_route_if "$prefix" || true)"
    [ -n "$cur_if" ] || continue
    if [ -n "${happ_if:-}" ] && [ "$cur_if" = "$happ_if" ]; then
      if /sbin/route -n delete -net "$prefix" >/dev/null 2>&1; then
        xray_conflict_routes_removed=true
        xray_conflicted_happ_if="$happ_if"
      fi
    elif [ -n "${incy_if:-}" ] && [ "$cur_if" = "$incy_if" ]; then
      if /sbin/route -n delete -net "$prefix" >/dev/null 2>&1; then
        xray_conflict_routes_removed=true
        xray_conflicted_incy_if="$incy_if"
      fi
    fi
  done
  for iff in "${happ_if:-}" "${incy_if:-}"; do
    [ -n "$iff" ] || continue
    if /usr/sbin/netstat -rn -f inet | awk -v i="$iff" '$1 == "default" && $4 == i {found=1} END {exit !found}'; then
      if /sbin/route -n delete default -interface "$iff" >/dev/null 2>&1; then
        if [ "$iff" = "${incy_if:-}" ]; then
          removed_incy_default_if="$iff"
          log "xray/INCY conflict: removed INCY default route ($iff)"
        else
          removed_happ_default_if="$iff"
          log "xray/Happ conflict: removed Happ default route ($iff)"
        fi
      fi
    fi
  done
}

restore_conflicting_client_routes() {
  local prefix iff
  detect_client_tuns_xray || true
  if [ -n "$removed_incy_default_if" ] && iface_has_ipv4 "$removed_incy_default_if"; then
    if ! /usr/sbin/netstat -rn -f inet | awk -v i="$removed_incy_default_if" '$1 == "default" && $4 == i {found=1} END {exit !found}'; then
      /sbin/route -n add default -interface "$removed_incy_default_if" >/dev/null 2>&1 \
        && log "restored INCY default route ($removed_incy_default_if)"
    fi
  fi
  if [ -n "$removed_happ_default_if" ] && iface_has_ipv4 "$removed_happ_default_if"; then
    if ! /usr/sbin/netstat -rn -f inet | awk -v i="$removed_happ_default_if" '$1 == "default" && $4 == i {found=1} END {exit !found}'; then
      /sbin/route -n add default -interface "$removed_happ_default_if" >/dev/null 2>&1 \
        && log "restored Happ default route ($removed_happ_default_if)"
    fi
  fi
  if $xray_conflict_routes_removed; then
    for iff in "$xray_conflicted_happ_if" "$xray_conflicted_incy_if"; do
      [ -n "$iff" ] || continue
      if ! iface_has_ipv4 "$iff"; then continue; fi
      for prefix in $XRAY_PREFIXES4; do
        if [ -z "$(prefix_route_if "$prefix" || true)" ]; then
          if [ "$iff" = "$xray_conflicted_happ_if" ]; then
            /sbin/route -n add -net "$prefix" 169.254.10.1 >/dev/null 2>&1 || true
          else
            /sbin/route -n add -net "$prefix" -interface "$iff" >/dev/null 2>&1 || true
          fi
        fi
      done
      log "restored conflicting client routes via $iff"
    done
  fi
  removed_incy_default_if=""
  removed_happ_default_if=""
  xray_conflict_routes_removed=false
  xray_conflicted_happ_if=""
  xray_conflicted_incy_if=""
}

cleanup_xray_routes() {
  local keep_colliding="${1:-}" had_default="" prefix half ip
  if [ "$keep_colliding" != "--keep-colliding-subnet" ]; then
    cleanup_colliding_subnet_routes
  fi
  rm -f "$XRAY_MARKER_FILE" 2>/dev/null || true
  for prefix in $owned_xray_redirected; do
    if [ -n "$owned_xray_redirected_if" ] && [ "$(prefix_route_if "$prefix" || true)" = "$owned_xray_redirected_if" ]; then
      /sbin/route -n delete -net "$prefix" >/dev/null 2>&1 || true
      log "xray: removed redirected $prefix via $owned_xray_redirected_if"
    fi
  done
  owned_xray_redirected=""
  owned_xray_redirected_if=""
  for half in $owned_xray_exit_halves; do
    if [ -n "$owned_xray_exit_if" ] && [ "$(exact_half_if "$half")" = "$owned_xray_exit_if" ]; then
      /sbin/route -n delete -net "$half" -interface "$owned_xray_exit_if" >/dev/null 2>&1 \
        || /sbin/route -n delete -net "$half" >/dev/null 2>&1 || true
      log "xray: removed exit-node $half via $owned_xray_exit_if"
    fi
  done
  owned_xray_exit_halves=""
  owned_xray_exit_if=""
  if [ -n "$owned_xray_host_if" ] && [ -n "$owned_xray_host_routes" ]; then
    for ip in $owned_xray_host_routes; do
      /sbin/route -n delete -host -ifscope "$owned_xray_host_if" "$ip" >/dev/null 2>&1 || true
    done
    log "xray: removed Tailscale endpoint routes via $owned_xray_host_if"
  fi
  owned_xray_host_routes=""
  owned_xray_host_if=""
  owned_xray_gw=""
  last_xray_host_sync=0
  if [ -n "$owned_xray_scoped_default_if" ]; then
    /sbin/route -n delete -ifscope "$owned_xray_scoped_default_if" default >/dev/null 2>&1 || true
    log "xray: removed interface-scoped default via $owned_xray_scoped_default_if"
    owned_xray_scoped_default_if=""
  fi
  xray_scoped_default_failed_if=""
  if [ -n "$owned_xray_default_if" ]; then
    had_default="$owned_xray_default_if"
    if delete_default_via_if "$owned_xray_default_if"; then
      log "xray: removed default route via $owned_xray_default_if"
    else
      log "xray: could not remove default route via $owned_xray_default_if"
    fi
    owned_xray_default_if=""
  fi
  if [ -n "$owned_xray_scoped_physical_if" ] || [ -n "$had_default" ]; then
    if ! physical_unscoped_default_exists; then
      restore_physical_default || true
    fi
  fi
  if [ -n "$owned_xray_scoped_physical_if" ]; then
    /sbin/route -n delete -ifscope "$owned_xray_scoped_physical_if" default >/dev/null 2>&1 || true
    log "xray: removed interface-scoped physical default via $owned_xray_scoped_physical_if"
    owned_xray_scoped_physical_if=""
  fi
  xray_tun_first_seen=0
  xray_reinstall_streak=0
}

cleanup() {
  cleanup_legacy
  cleanup_xray_routes
  cleanup_colliding_subnet_routes
}

demote_physical_unscoped_default() {
  if [ -n "${saved_uplink_if:-}" ] && [ -n "${saved_uplink_gw:-}" ]; then
    if /usr/sbin/netstat -rn -f inet | awk -v i="$saved_uplink_if" '$1 == "default" && $2 ~ /^[0-9.]+$/ && $3 !~ /I/ && $4 == i {found=1} END {exit !found}'; then
      if /sbin/route -n delete default "$saved_uplink_gw" >/dev/null 2>&1; then
        log "xray: demoted physical default via $saved_uplink_gw ($saved_uplink_if) to interface scope"
      fi
    fi
  fi
}

install_xray_default() {
  local iface="$1" gw="$2" added=false
  [ -n "$iface" ] || return 0
  if [ -z "$owned_xray_default_if" ]; then
    # Keep a scoped copy on the physical uplink for Xray's own IP_BOUND_IF
    # sockets before touching the unscoped default route.
    if [ -z "$owned_xray_scoped_physical_if" ] && [ -n "${saved_uplink_if:-}" ] && [ -n "${saved_uplink_gw:-}" ] && iface_has_ipv4 "$saved_uplink_if"; then
      if ! has_scoped_default "$saved_uplink_if"; then
        if /sbin/route -n add -ifscope "$saved_uplink_if" default "$saved_uplink_gw" >/dev/null 2>&1; then
          owned_xray_scoped_physical_if="$saved_uplink_if"
          log "xray: added interface-scoped physical default via $saved_uplink_gw ($saved_uplink_if)"
        fi
      fi
    fi
    if /sbin/route -n add default -interface "$iface" >/dev/null 2>&1; then
      added=true
      log "xray: installed default route via Xray TUN $iface"
    else
      # Some macOS versions reject a second unscoped default route; demote the
      # physical default to scoped (already copied above) and retry.
      demote_physical_unscoped_default
      if /sbin/route -n add default -interface "$iface" >/dev/null 2>&1; then
        added=true
        log "xray: installed default route via Xray TUN $iface"
      elif [ -n "$gw" ] && /sbin/route -n add default "$gw" >/dev/null 2>&1; then
        added=true
        log "xray: installed default route via Xray TUN gateway $gw ($iface)"
      fi
    fi
    if [ "$added" = true ]; then
      owned_xray_default_if="$iface"
      demote_physical_unscoped_default
    else
      if ! physical_unscoped_default_exists; then restore_physical_default || true; fi
      log "xray: failed to install default route via Xray TUN $iface"
      return 1
    fi
  fi
  if [ -n "$owned_xray_default_if" ] && ! unscoped_default_via_if "$owned_xray_default_if"; then
    if /sbin/route -n add default -interface "$owned_xray_default_if" >/dev/null 2>&1; then
      log "xray: restored missing default route via Xray TUN $owned_xray_default_if"
    elif [ -n "$gw" ] && /sbin/route -n add default "$gw" >/dev/null 2>&1; then
      log "xray: restored missing default route via $gw"
    fi
  fi
  return 0
}

install_xray_scoped_default() {
  local iface="$1" gw="$2"
  [ -n "$iface" ] || return 0
  if [ -n "$owned_xray_scoped_default_if" ]; then return 0; fi
  if has_scoped_default "$iface"; then return 0; fi
  if [ -n "$gw" ] && /sbin/route -n add -ifscope "$iface" default "$gw" >/dev/null 2>&1; then
    owned_xray_scoped_default_if="$iface"
    xray_scoped_default_failed_if=""
    log "xray: installed interface-scoped default via $gw ($iface) for tailscaled underlay"
  elif /sbin/route -n add -ifscope "$iface" default -interface "$iface" >/dev/null 2>&1; then
    owned_xray_scoped_default_if="$iface"
    xray_scoped_default_failed_if=""
    log "xray: installed interface-scoped default via $iface for tailscaled underlay"
  elif [ "$xray_scoped_default_failed_if" != "$iface" ]; then
    xray_scoped_default_failed_if="$iface"
    log "xray: failed to install interface-scoped default via $iface"
  fi
}

sync_tailscale_host_routes_xray() {
  local iface="$1" gw="$2"
  local endpoints current desired ip added removed new_list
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
        if { [ -n "$gw" ] && /sbin/route -n add -host -ifscope "$iface" "$ip" "$gw" >/dev/null 2>&1; } \
          || /sbin/route -n add -host -ifscope "$iface" "$ip" -interface "$iface" >/dev/null 2>&1; then
          new_list="$new_list $ip"
          added=$((added + 1))
        fi ;;
    esac
  done
  removed=0
  for ip in $owned_xray_host_routes; do
    case "$desired" in
      *" $ip "*) ;;
      *)
        if [ "$(scoped_host_route_if "$ip" || true)" = "$iface" ]; then
          /sbin/route -n delete -host -ifscope "$iface" "$ip" >/dev/null 2>&1 || true
          removed=$((removed + 1))
        fi ;;
    esac
  done
  owned_xray_host_routes="$new_list"
  owned_xray_host_if="$iface"
  owned_xray_gw="$gw"
  if [ "$added" -gt 0 ] || [ "$removed" -gt 0 ]; then
    log "xray: updated Tailscale endpoint routes via $iface (+$added/-$removed)"
  fi
}

ensure_xray_tailnet_routes() {
  local ts_if="$1" cur_if
  [ -n "$ts_if" ] || return 0
  cur_if="$(/usr/sbin/netstat -rn -f inet | awk '$1 == "100.64/10" || $1 == "100.64.0.0/10" {print $4; exit}')"
  if [ -z "$cur_if" ]; then
    if /sbin/route -n add -net 100.64.0.0/10 -interface "$ts_if" >/dev/null 2>&1; then
      log "xray: pinned 100.64.0.0/10 via Tailscale $ts_if"
    fi
  elif [ "$cur_if" != "$ts_if" ]; then
    if /sbin/route -n change -net 100.64.0.0/10 -interface "$ts_if" >/dev/null 2>&1; then
      log "xray: re-pinned 100.64.0.0/10 via Tailscale $ts_if (was $cur_if)"
    fi
  fi
  cur_if="$(/usr/sbin/netstat -rn -f inet6 | awk '$1 == "fd7a:115c:a1e0::/48" || $1 == "fd7a:115c:a1e0::" {print $4; exit}')"
  if [ -z "$cur_if" ]; then
    if /sbin/route -n add -inet6 -net fd7a:115c:a1e0:: -prefixlen 48 -interface "$ts_if" >/dev/null 2>&1; then
      owned_xray_tailnet6_added="$ts_if"
      log "xray: pinned fd7a:115c:a1e0::/48 via Tailscale $ts_if"
    fi
  elif [ "$cur_if" != "$ts_if" ]; then
    if /sbin/route -n change -inet6 -net fd7a:115c:a1e0:: -prefixlen 48 -interface "$ts_if" >/dev/null 2>&1; then
      log "xray: re-pinned fd7a:115c:a1e0::/48 via Tailscale $ts_if (was $cur_if)"
    fi
  fi
}

xray_prefix_is_owned() {
  case " $owned_xray_redirected " in *" $1 "*) return 0 ;; esac
  return 1
}

redirect_xray_prefixes_to_ts() {
  local ts_if="$1" exit_id="$2" prefix cur_if
  for prefix in $XRAY_PREFIXES4; do
    cur_if="$(prefix_route_if "$prefix" || true)"
    if [ "$cur_if" != "$ts_if" ]; then
      if set_route_prefix_if "$prefix" "$ts_if"; then
        case " $owned_xray_redirected " in *" $prefix "*) ;; *) owned_xray_redirected="$owned_xray_redirected $prefix" ;; esac
        owned_xray_redirected_if="$ts_if"
        log "xray: redirected $prefix via $ts_if for exit node $exit_id"
      fi
    fi
  done
  cur_if="$(exact_half_if 0.0.0.0/1 || true)"
  if [ "$cur_if" != "$ts_if" ]; then
    if set_route_prefix_if 0.0.0.0/1 "$ts_if"; then
      case " $owned_xray_exit_halves " in *" 0.0.0.0/1 "*) ;; *) owned_xray_exit_halves="$owned_xray_exit_halves 0.0.0.0/1" ;; esac
      owned_xray_exit_if="$ts_if"
      log "xray: installed 0.0.0.0/1 via $ts_if for exit node $exit_id"
    fi
  fi
}

restore_xray_prefixes() {
  local ts_if="${1:-}" exit_id="${2:-}"
  : "$ts_if" "$exit_id"
  local prefix cur_if
  for prefix in $XRAY_PREFIXES4; do
    cur_if="$(prefix_route_if "$prefix" || true)"
    if [ "$cur_if" = "$xray_tun" ]; then continue; fi
    if [ -z "$cur_if" ] && [ $((xray_now - xray_tun_first_seen)) -lt 3 ] && ! xray_prefix_is_owned "$prefix"; then
      continue
    fi
    if set_route_prefix_gateway "$prefix" "$xray_gw4_addr" "$xray_tun"; then
      log "xray: restored $prefix via Xray TUN $xray_tun"
    fi
  done
  local half
  for half in $owned_xray_exit_halves; do
    if [ "$(exact_half_if "$half")" = "${owned_xray_exit_if:-$xray_tun}" ]; then
      /sbin/route -n delete -net "$half" -interface "$owned_xray_exit_if" >/dev/null 2>&1 \
        || /sbin/route -n delete -net "$half" >/dev/null 2>&1 || true
      log "xray: removed exit-node $half via $owned_xray_exit_if"
    fi
  done
  owned_xray_exit_halves=""
  owned_xray_exit_if=""
  owned_xray_redirected=""
  owned_xray_redirected_if=""
}

run_xray_tick() {
  local now="$1"
  xray_now="$now"
  local status st eid self_ip iface prefs
  xray_tun="$(detect_xray_tun || true)"
  detect_client_tuns_xray || true
  remove_conflicting_tun_routes

  if [ "$xray_enabled" != true ]; then
    cleanup_xray_routes
    return 0
  fi

  if [ "$xray_state" != "running" ] || [ -z "$xray_tun" ]; then
    cleanup_xray_routes
    cleanup_legacy
    return 0
  fi

  if [ "$xray_tun_first_seen" -eq 0 ]; then
    xray_tun_first_seen=$now
  fi
  xray_gw4_addr="$(strip_cidr "$xray_gw4")"
  xray_gw6_addr="$(strip_cidr "$xray_gw6")"

  if [ -z "${saved_uplink_gw:-}" ] || [ -z "${saved_uplink_if:-}" ] || ! iface_has_ipv4 "$saved_uplink_if"; then
    cleanup_xray_routes
    return 0
  fi

  # Tailscale status is optional: Xray internet routing must still work when
  # tailscaled is stopped/restarting. Cache the last valid status for one
  # transient unreadable tick.
  if [ -S "$SOCKET" ]; then
    status=$(run_with_timeout 2 "$TS" --socket="$SOCKET" status --json 2>/dev/null || true)
    if [ -n "$status" ]; then
      st=$(printf '%s' "$status" | field BackendState || true)
      eid=$(printf '%s' "$status" | field ExitNodeStatus.ID || true)
      self_ip=$(printf '%s' "$status" | field Self.TailscaleIPs.0 || true)
      if [ -n "$st" ]; then
        xray_ts_state_cached="$st"
        xray_exit_id_cached="$eid"
        xray_ts_if_cached=""
        xray_primary_routes_cached="$(printf '%s' "$status" | status_primary_routes_ipv4 || true)"
        prefs=$(run_with_timeout 2 "$TS" --socket="$SOCKET" debug prefs 2>/dev/null || true)
        xray_route_all_cached=$(printf '%s' "$prefs" | field RouteAll || true)
        xray_exit_allow_lan_cached=$(printf '%s' "$prefs" | field ExitNodeAllowLANAccess || true)
        if [ -n "$self_ip" ]; then
          for iface in $(/sbin/ifconfig -l); do
            case "$iface" in utun*)
              if /sbin/ifconfig "$iface" 2>/dev/null | awk -v ip="$self_ip" '$1=="inet" && $2==ip {found=1} END {exit !found}'; then
                xray_ts_if_cached="$iface"
                break
              fi ;;
            esac
          done
        fi
        xray_unreadable_ticks=0
      else
        xray_unreadable_ticks=$((xray_unreadable_ticks + 1))
      fi
    else
      xray_unreadable_ticks=$((xray_unreadable_ticks + 1))
    fi
  else
    xray_ts_if_cached=""
    xray_ts_state_cached=""
    xray_exit_id_cached=""
    xray_primary_routes_cached=""
    xray_route_all_cached=""
    xray_exit_allow_lan_cached=""
    xray_unreadable_ticks=0
  fi
  if [ "$xray_unreadable_ticks" -ge 2 ]; then
    xray_ts_if_cached=""
    xray_ts_state_cached=""
    xray_exit_id_cached=""
    xray_primary_routes_cached=""
    xray_route_all_cached=""
    xray_exit_allow_lan_cached=""
  fi

  local ts_running=false use_exit=false
  if [ -n "$xray_ts_if_cached" ] && [ "$xray_ts_state_cached" = "Running" ]; then
    ts_running=true
  fi
  if $ts_running && [ -n "$xray_exit_id_cached" ] && [ -n "$xray_ts_if_cached" ]; then
    use_exit=true
  fi

  install_xray_default "$xray_tun" "$xray_gw4_addr" || true

  if $use_exit; then
    redirect_xray_prefixes_to_ts "$xray_ts_if_cached" "$xray_exit_id_cached"
  else
    restore_xray_prefixes
  fi

  if $ts_running; then
    install_xray_scoped_default "$xray_tun" "$xray_gw4_addr"
    if [ "$owned_xray_host_if" != "$xray_tun" ] || [ "$last_xray_host_sync" -eq 0 ] || [ $((now - last_xray_host_sync)) -ge 10 ]; then
      sync_tailscale_host_routes_xray "$xray_tun" "$xray_gw4_addr"
      last_xray_host_sync=$now
    fi
    ensure_xray_tailnet_routes "$xray_ts_if_cached"
  fi

  sync_colliding_subnet_routes "$xray_ts_if_cached" "$xray_primary_routes_cached" \
    "$xray_route_all_cached" "$xray_exit_allow_lan_cached" "$xray_ts_state_cached" || true

  if $exit_dns_installed; then remove_exit_dns; fi
  # Use the current time, not the tick-start timestamp: slow endpoint/DNS
  # syncs must not make a freshly written heartbeat look stale immediately.
  write_xray_marker "$xray_tun" "$(date +%s)"
}

startup_cleanup_stale_xray() {
  rm -f "$XRAY_MARKER_FILE" 2>/dev/null || true
  if [ -f "$XRAY_STALE_FILE" ]; then
    local gw4 gw6 stale_if
    gw4="$(/usr/bin/plutil -extract tun.ipv4Gateways.0 raw -o - "$XRAY_STALE_FILE" 2>/dev/null || true)"
    gw6="$(/usr/bin/plutil -extract tun.ipv6Gateways.0 raw -o - "$XRAY_STALE_FILE" 2>/dev/null || true)"
    stale_if="$(detect_xray_tun_with_gateways "$gw4" "$gw6" || true)"
    if [ -n "$stale_if" ]; then
      delete_default_via_if "$stale_if" || true
      /sbin/route -n delete -ifscope "$stale_if" default >/dev/null 2>&1 || true
      log "stale startup: removed leftover Xray default routes via $stale_if"
    fi
    if ! physical_unscoped_default_exists; then
      restore_physical_default || true
    fi
    rm -f "$XRAY_STALE_FILE" 2>/dev/null || true
    log "stale startup: cleaned stale Xray state"
  fi
}

# Allow shell regression tests to source the route helpers without starting
# the watchdog loop or touching the live routing table.
if [ "${BASH_SOURCE[0]:-}" = "$0" ]; then

trap 'cleanup; exit 0' TERM INT HUP

if [ "${1:-}" = "--parse-state" ]; then
  read_xray_state
  detect_client_tuns_xray || true
  xray_tun="$(detect_xray_tun || true)"
  printf 'enabled=%s state=%s gw4=%s gw6=%s tun=%s happ=%s incy=%s\n' \
    "$xray_enabled" "$xray_state" "${xray_gw4:-}" "${xray_gw6:-}" "${xray_tun:-}" "${happ_if:-}" "${incy_if:-}"
  exit 0
fi

startup_cleanup_stale_xray

last_tick=$(date +%s)
hold_until=0
unreadable_ticks=0
missing_default_ticks=0
reinstall_streak=0

while true; do
  now=$(date +%s)
  read_xray_state
  # Ticks are 3 s apart; a long gap means the Mac slept. Drop /1 routes on wake
  # and let the physical link and any client VPN settle before re-adding.
  if [ $((now - last_tick)) -gt 30 ]; then
    cleanup
    if [ "$prev_socket_present" = true ] || [ "$prev_state" = "Running" ]; then
      restore_physical_lan_route "$saved_uplink_subnet" "$saved_uplink_if" || true
      lan_restore_grace=3
    fi
    if [ "$xray_enabled" = true ]; then
      hold_until=$((now + 5))
      log "wake detected; Xray chain reset, fail-closed retained"
    else
      hold_until=$((now + 20))
      log "wake detected; split routes held for 20 s"
    fi
    missing_default_ticks=0
    reinstall_streak=0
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
  if [ -n "${saved_uplink_if:-}" ] && iface_has_ipv4 "$saved_uplink_if"; then
    cur_subnet="$(iface_ipv4_cidr "$saved_uplink_if" || true)"
    if [ -n "$cur_subnet" ]; then
      saved_uplink_subnet="$cur_subnet"
    fi
  fi

  # Re-check the physical LAN route for a few ticks after a teardown to catch
  # route deletions that happen slightly after tailscaled reports Stopped.
  if [ "$lan_restore_grace" -gt 0 ]; then
    restore_physical_lan_route "$saved_uplink_subnet" "$saved_uplink_if" || true
    lan_restore_grace=$((lan_restore_grace - 1))
  fi

  socket_present=false
  if [ -S "$SOCKET" ]; then socket_present=true; fi
  if [ "$prev_socket_present" = true ] && [ "$socket_present" = false ]; then
    restore_physical_lan_route "$saved_uplink_subnet" "$saved_uplink_if" || true
    lan_restore_grace=3
  fi
  prev_socket_present="$socket_present"

  # Xray TUN outer mode (PR7): the watchdog owns routes for Xray TUN plus
  # Tailscale utun and leaves the legacy direct/Happ/INCY branch untouched
  # whenever Xray is disabled/missing.
  if [ "$xray_enabled" = true ]; then
    if [ "$xray_was_active" != true ]; then
      cleanup
      if [ "$socket_present" = true ] || [ "$prev_state" = "Running" ]; then
        restore_physical_lan_route "$saved_uplink_subnet" "$saved_uplink_if" || true
        lan_restore_grace=3
      fi
      reinstall_streak=0
      xray_unreadable_ticks=0
      xray_ts_if_cached=""
      xray_ts_state_cached=""
      xray_exit_id_cached=""
      xray_primary_routes_cached=""
      xray_route_all_cached=""
      xray_exit_allow_lan_cached=""
      xray_was_active=true
    fi
    if [ "$now" -lt "$hold_until" ]; then
      cleanup_xray_routes
      sleep 1
      continue
    fi
    run_xray_tick "$now"
    sleep 1
    continue
  fi

  if [ "$xray_was_active" = true ]; then
    cleanup_xray_routes
    restore_conflicting_client_routes
    if [ "$socket_present" = true ] || [ "$prev_state" = "Running" ]; then
      restore_physical_lan_route "$saved_uplink_subnet" "$saved_uplink_if" || true
      lan_restore_grace=3
    fi
    xray_was_active=false
    xray_ts_if_cached=""
    xray_ts_state_cached=""
    xray_exit_id_cached=""
    xray_primary_routes_cached=""
    xray_route_all_cached=""
    xray_exit_allow_lan_cached=""
    xray_unreadable_ticks=0
    unreadable_ticks=0
    missing_default_ticks=0
    reinstall_streak=0
  fi

  # Never leave /1 routes pointing into a tunnel interface that lost its IPv4
  # address or disappeared (e.g. tailscaled crashed or restarted).
  if [ -n "$owned_if" ] && ! iface_has_ipv4 "$owned_if"; then
    log "owned interface $owned_if is down; cleaning up split routes"
    cleanup
    restore_physical_lan_route "$saved_uplink_subnet" "$saved_uplink_if" || true
    lan_restore_grace=3
  fi
  if [ -n "$owned_happ_if" ] && ! iface_has_ipv4 "$owned_happ_if"; then
    log "owned Happ interface $owned_happ_if is down; cleaning up Happ redirects"
    cleanup
    restore_physical_lan_route "$saved_uplink_subnet" "$saved_uplink_if" || true
    lan_restore_grace=3
  fi

  # When tailscaled is not running (e.g. Tailbar was quit), stay completely out
  # of the way so Happ/INCY routes are never touched.
  if [ ! -S "$SOCKET" ]; then
    if [ -n "$owned_routes" ] || [ -n "$owned_happ_routes" ] || [ -n "$owned_host_routes" ] || \
       [ -n "$owned_subnet_routes" ] || [ -n "$owned_subnet_if" ] || [ -n "$owned_subnet_gw_route" ] || $exit_dns_installed; then
      cleanup
      restore_physical_lan_route "$saved_uplink_subnet" "$saved_uplink_if" || true
      lan_restore_grace=3
    fi
    prev_state=""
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
  primary_routes="$(printf '%s' "$status" | status_primary_routes_ipv4 || true)"
  prefs=$(run_with_timeout 2 "$TS" --socket="$SOCKET" debug prefs 2>/dev/null || true)
  route_all=$(printf '%s' "$prefs" | field RouteAll || true)
  exit_allow_lan=$(printf '%s' "$prefs" | field ExitNodeAllowLANAccess || true)

  if [ -z "$state" ]; then
    unreadable_ticks=$((unreadable_ticks + 1))
    # One unreadable tick can happen during a transient socket hiccup; two in a
    # row means tailscaled is gone or wedged — drop /1 routes to avoid blackhole.
    if [ "$unreadable_ticks" -ge 2 ] && { [ -n "$owned_routes" ] || [ -n "$owned_happ_routes" ] || [ -n "$owned_host_routes" ] || \
       [ -n "$owned_subnet_routes" ] || [ -n "$owned_subnet_if" ] || [ -n "$owned_subnet_gw_route" ] || $exit_dns_installed; }; then
      log "tailscaled unreachable for $unreadable_ticks ticks; cleaning up split routes and exit DNS"
      cleanup
      restore_physical_lan_route "$saved_uplink_subnet" "$saved_uplink_if" || true
      lan_restore_grace=3
    fi
    sleep 1
    continue
  fi
  unreadable_ticks=0
  state_was_running=false
  if [ "$prev_state" = "Running" ] && [ "$state" != "Running" ]; then
    state_was_running=true
  fi
  prev_state="$state"
  if $state_was_running; then
    restore_physical_lan_route "$saved_uplink_subnet" "$saved_uplink_if" || true
    lan_restore_grace=3
  fi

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
      restore_physical_lan_route "$saved_uplink_subnet" "$saved_uplink_if" || true
      lan_restore_grace=3
      reinstall_streak=0
    fi
    if [ -n "$owned_happ_if" ] && [ "$owned_happ_if" != "$happ_if" ]; then
      cleanup
      restore_physical_lan_route "$saved_uplink_subnet" "$saved_uplink_if" || true
      lan_restore_grace=3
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
      existing=$(exact_half_if "$half" || true)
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
    had_cleanup_work=false
    if [ -n "$owned_routes" ] || [ -n "$owned_happ_routes" ] || [ -n "$owned_host_routes" ] || \
       [ -n "$owned_scoped_default_if" ] || $exit_dns_installed || \
       [ -n "$owned_xray_default_if" ] || [ -n "$owned_xray_redirected" ] || \
       [ -n "$owned_xray_exit_halves" ] || [ -n "$owned_xray_host_routes" ] || \
       [ -n "$owned_xray_scoped_default_if" ] || [ -n "$owned_xray_scoped_physical_if" ]; then
      had_cleanup_work=true
    fi
    if [ "$state" = "Running" ]; then
      # Preserve colliding-subnet split routes while Tailscale stays connected;
      # sync_colliding_subnet_routes reconciles them at the end of this tick.
      cleanup_legacy
      cleanup_xray_routes --keep-colliding-subnet
    else
      cleanup
    fi
    reinstall_streak=0
    # Clearing an exit node in Homebrew tailscaled can immediately wipe en0's
    # default route (tailscale#21395). Restore it right away on teardown.
    if $was_active && ! $incy_tun && ! $happ_tun && [ -z "$(route_if default)" ]; then
      restore_physical_default || true
    fi
    # Homebrew tailscaled's userspace router also deletes the physical LAN
    # subnet route when tearing down a peer-advertised route or exit node.
    if $state_was_running || $was_active || $had_cleanup_work; then
      restore_physical_lan_route "$saved_uplink_subnet" "$saved_uplink_if" || true
      lan_restore_grace=3
    fi
  fi

  if [ "$now" -ge "$hold_until" ]; then
    sync_colliding_subnet_routes "$ts_if" "$primary_routes" "$route_all" "$exit_allow_lan" "$state" || true
  fi

  if [ "$state" = "Running" ] || [ "$state" = "Starting" ] || \
     [ -n "$owned_routes" ] || [ -n "$owned_happ_routes" ] || [ -n "$owned_host_routes" ] || \
     [ -n "$owned_subnet_routes" ]; then
    sleep 1
  else
    sleep 3
  fi
done

fi
