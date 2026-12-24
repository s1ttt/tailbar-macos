#!/bin/bash
# Regression tests for tailscale-watchdog.sh IPv4 /1 route detection and
# reconciliation. Runs on netstat fixtures with a stubbed route command, so it
# never modifies the live routing table and does not need root.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WATCHDOG="$SCRIPT_DIR/../tailscale-watchdog.sh"
ORIG_PATH="$PATH"

# Sourcing defines helpers only; the main loop is guarded by BASH_SOURCE.
# shellcheck source=../tailscale-watchdog.sh
. "$WATCHDOG"
PATH="$ORIG_PATH"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tailbar-watchdog-test.XXXXXX")" || exit 1
trap 'rm -rf "$TMP_DIR"' EXIT

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); printf 'PASS: %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1"; }

assert_eq() { # label expected actual
  if [ "$2" = "$3" ]; then
    pass "$1"
  else
    fail "$1 (expected '$2', got '$3')"
  fi
}

check_exact() { # label half expected_iface (empty means must fail)
  local label="$1" half="$2" expected="$3" got rc
  got="$(exact_half_if "$half" 2>/dev/null)"
  rc=$?
  if [ -z "$expected" ]; then
    if [ "$rc" -ne 0 ] && [ -z "$got" ]; then
      pass "$label"
    else
      fail "$label (expected failure/empty, got rc=$rc out='$got')"
    fi
  elif [ "$rc" -eq 0 ] && [ "$got" = "$expected" ]; then
    pass "$label"
  else
    fail "$label (expected '$expected', got rc=$rc out='$got')"
  fi
}

FIXTURE=""
ROUTE_LOG=""
ROUTE_MODE="normal"

netstat_inet() { cat "$FIXTURE"; }

rewrite_fixture() { # op prefix iface
  local op="$1" prefix="$2" iface="${3:-}" tmp="$FIXTURE.tmp.$$"
  awk -v op="$op" -v prefix="$prefix" -v iface="$iface" '
    function target(dest) {
      if (prefix == "0.0.0.0/1") return dest == "0/1" || dest == "0.0.0.0/1"
      if (prefix == "128.0.0.0/1") return dest == "128.0/1" || dest == "128.0.0.0/1"
      if (prefix == "1.0.0.0/8") return dest == "1" || dest == "1.0.0.0/8"
      return dest == prefix || dest == prefix "/32"
    }
    {
      if (target($1)) {
        if (op == "delete") next
        if (op == "change") { $4 = iface; print; next }
      }
      print
    }
  ' "$FIXTURE" > "$tmp" && mv "$tmp" "$FIXTURE"
}

route_cmd() {
  local op="${1:-}" prefix="${3:-}" iface="${5:-}"
  if [ -n "$ROUTE_LOG" ]; then
    printf '%s\n' "$*" >> "$ROUTE_LOG"
  fi
  case "$ROUTE_MODE" in
    lie-change)
      if [ "$op" = "change" ]; then return 0; fi
      ;;
    fail-add)
      if [ "$op" = "add" ]; then return 1; fi
      ;;
    fail-cloning)
      if [ "$op" = "add" ]; then
        case " $* " in *" -cloning "*) return 1 ;; esac
      fi
      ;;
    fail-host-add)
      if [ "$op" = "add" ] && [ "${2:-}" = "-host" ]; then return 1; fi
      ;;
  esac
  case "$op" in
    add)
      if [ "${2:-}" = "-host" ]; then
        printf '%-18s link#99            UHLS                %s\n' "$prefix/32" "$iface" >> "$FIXTURE"
      else
        case "$prefix" in
          0.0.0.0/1) printf '0/1                link#99            UScg                %s\n' "$iface" >> "$FIXTURE" ;;
          128.0.0.0/1) printf '128.0/1            link#99            UScg                %s\n' "$iface" >> "$FIXTURE" ;;
          *) printf '%-18s link#99            UScg                %s\n' "$prefix" "$iface" >> "$FIXTURE" ;;
        esac
      fi
      ;;
    change)
      rewrite_fixture change "$prefix" "$iface"
      ;;
    delete)
      rewrite_fixture delete "$prefix"
      ;;
  esac
  return 0
}

ROUTE_LOG="$TMP_DIR/route.log"

# Stub ifconfig from per-interface fixture files so CIDR derivation and IPv4
# presence checks never inspect the live host interfaces.
IFCFG_DIR="$TMP_DIR/ifconfig"
mkdir -p "$IFCFG_DIR"
ifconfig() {
  local iface="${1:-}"
  if [ -n "$iface" ] && [ -f "$IFCFG_DIR/$iface" ]; then
    cat "$IFCFG_DIR/$iface"
    return 0
  fi
  return 1
}

# Fixture 1: Xray TUN + Tailscale exit node with stale/other default routes and
# no real 0.0.0.0/1 route (the R1 live state).
XRAY_NO_HALF="$TMP_DIR/xray-no-half.netstat"
cat > "$XRAY_NO_HALF" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            link#31            UScg                utun7
default            172.20.10.1        UGScIg                en0
default            172.19.0.1         UGScIg                utun262
1                  link#31            UGSc                utun7
2/7                link#31            UGSc                utun7
4/6                link#31            UGSc                utun7
8/5                link#31            UGSc                utun7
16/4               link#31            UGSc                utun7
32/3               link#31            UGSc                utun7
64/2               link#31            UGSc                utun7
128.0/1            link#31            UGSc                utun7
EOF

# Fixture 2: Legacy exit-node state with a real 0/1 half via Tailscale utun.
LEGACY_HALF="$TMP_DIR/legacy-half.netstat"
cat > "$LEGACY_HALF" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            172.20.10.1        UGScg                 en0
0/1                link#27            UScg                utun7
128.0/1            link#27            UScg                utun7
EOF

# Fixture 3: Full dotted destinations as used by some netstat versions.
FULL_HALF="$TMP_DIR/full-half.netstat"
cat > "$FULL_HALF" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            172.20.10.1        UGScg                 en0
0.0.0.0/1          link#27            UScg                utun7
128.0.0.0/1        link#27            UScg                utun7
EOF

# Fixture 4: A default route and exact /1 halves coexist on different tun
# interfaces; exact detection must report the /1 interface, not the default's.
COEXIST_HALF="$TMP_DIR/coexist-half.netstat"
cat > "$COEXIST_HALF" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            link#31            UScg                utun7
default            172.20.10.1        UGScIg                en0
0/1                link#27            UScg                utun9
128.0/1            link#27            UScg                utun9
EOF

# Fixture 5: 0.0.0.0/1 exists on a different interface than the desired one.
OTHER_IF_HALF="$TMP_DIR/other-if-half.netstat"
cat > "$OTHER_IF_HALF" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            172.20.10.1        UGScg                 en0
0/1                link#27            UScg                utun9
128.0/1            link#27            UScg                utun9
EOF

# --- exact_half_if / parser detection -------------------------------------

FIXTURE="$XRAY_NO_HALF"
check_exact "Xray fixture: no 0.0.0.0/1 returns failure/empty" "0.0.0.0/1" ""
check_exact "Xray fixture: default routes are not mistaken for 0.0.0.0/1" "0.0.0.0/1" ""
check_exact "Xray fixture: 128.0.0.0/1 detected for cleanup" "128.0.0.0/1" "utun7"

FIXTURE="$LEGACY_HALF"
check_exact "Legacy fixture: 0/1 detected via utun7" "0.0.0.0/1" "utun7"
check_exact "Legacy fixture: 128.0/1 detected via utun7" "128.0.0.0/1" "utun7"

FIXTURE="$FULL_HALF"
check_exact "Full notation: 0.0.0.0/1 detected via utun7" "0.0.0.0/1" "utun7"
check_exact "Full notation: 128.0.0.0/1 detected via utun7" "128.0.0.0/1" "utun7"

FIXTURE="$COEXIST_HALF"
check_exact "Default + 0/1 coexist: exact 0/1 interface wins" "0.0.0.0/1" "utun9"
check_exact "Default + 128/1 coexist: exact 128/1 interface wins" "128.0.0.0/1" "utun9"

# --- route reconciliation decisions ---------------------------------------

assert_eq "Decision: absent route needs add" "add" "$(route_reconcile_action "" "utun7")"
assert_eq "Decision: route already on desired iface is a no-op" "none" "$(route_reconcile_action "utun7" "utun7")"
assert_eq "Decision: route on other iface needs replace" "replace" "$(route_reconcile_action "utun9" "utun7")"

# --- set_route_prefix_if with stubbed route command -----------------------

# Scenario A: exact /1 absent while a default via utun7 exists. Must issue a
# real `add` (never `change`, which can match /0), preserve the default, and
# not install again on the following tick.
cp "$XRAY_NO_HALF" "$TMP_DIR/scenario-a.netstat"
FIXTURE="$TMP_DIR/scenario-a.netstat"
ROUTE_MODE="normal"
: > "$ROUTE_LOG"
if set_route_prefix_if 0.0.0.0/1 utun7; then
  pass "Absent 0/1: install succeeds after add"
else
  fail "Absent 0/1: install succeeds after add"
fi
assert_eq "Absent 0/1: only add is issued (no change/delete)" \
  "add -net 0.0.0.0/1 -interface utun7" "$(cat "$ROUTE_LOG")"
check_exact "Absent 0/1: exact route now resolves to utun7" "0.0.0.0/1" "utun7"
if grep -q '^default[[:space:]].*utun7$' "$FIXTURE"; then
  pass "Absent 0/1: pre-existing default route is left untouched"
else
  fail "Absent 0/1: pre-existing default route is left untouched"
fi
: > "$ROUTE_LOG"
if set_route_prefix_if 0.0.0.0/1 utun7; then
  pass "Already installed 0/1: next tick succeeds"
else
  fail "Already installed 0/1: next tick succeeds"
fi
assert_eq "Already installed 0/1: no route commands on next tick" "" "$(cat "$ROUTE_LOG")"

# Scenario B: exact /1 already on desired interface (legacy fixture): no route
# commands at all, so no repeated "installed 0.0.0.0/1" churn.
cp "$LEGACY_HALF" "$TMP_DIR/scenario-b.netstat"
FIXTURE="$TMP_DIR/scenario-b.netstat"
ROUTE_MODE="normal"
: > "$ROUTE_LOG"
if set_route_prefix_if 0.0.0.0/1 utun7; then
  pass "Existing 0/1 on utun7: reconcile succeeds"
else
  fail "Existing 0/1 on utun7: reconcile succeeds"
fi
assert_eq "Existing 0/1 on utun7: no route commands issued" "" "$(cat "$ROUTE_LOG")"

# Scenario C: exact /1 exists on another interface; in-place change moves it
# and verification succeeds (no delete/add).
cp "$OTHER_IF_HALF" "$TMP_DIR/scenario-c.netstat"
FIXTURE="$TMP_DIR/scenario-c.netstat"
ROUTE_MODE="normal"
: > "$ROUTE_LOG"
if set_route_prefix_if 0.0.0.0/1 utun7; then
  pass "0/1 on other iface: change to utun7 succeeds"
else
  fail "0/1 on other iface: change to utun7 succeeds"
fi
assert_eq "0/1 on other iface: only change is issued" \
  "change -net 0.0.0.0/1 -interface utun7" "$(cat "$ROUTE_LOG")"
check_exact "0/1 on other iface: exact route moved to utun7" "0.0.0.0/1" "utun7"

# Scenario D: `route change` lies and returns success without moving the exact
# route. Watchdog must verify via netstat, delete the exact route, and add it
# fresh rather than trusting change's exit status.
cp "$OTHER_IF_HALF" "$TMP_DIR/scenario-d.netstat"
FIXTURE="$TMP_DIR/scenario-d.netstat"
ROUTE_MODE="lie-change"
: > "$ROUTE_LOG"
if set_route_prefix_if 0.0.0.0/1 utun7; then
  pass "Lying change: falls back to delete+add and succeeds"
else
  fail "Lying change: falls back to delete+add and succeeds"
fi
assert_eq "Lying change: change then delete then add" \
  "change -net 0.0.0.0/1 -interface utun7
delete -net 0.0.0.0/1 -interface utun9
add -net 0.0.0.0/1 -interface utun7" "$(cat "$ROUTE_LOG")"
check_exact "Lying change: exact route ends on utun7" "0.0.0.0/1" "utun7"

# Scenario E: add fails; function reports failure and does not claim ownership
# of a route that is not actually present.
cp "$XRAY_NO_HALF" "$TMP_DIR/scenario-e.netstat"
FIXTURE="$TMP_DIR/scenario-e.netstat"
ROUTE_MODE="fail-add"
: > "$ROUTE_LOG"
if set_route_prefix_if 0.0.0.0/1 utun7; then
  fail "Failed add: reconcile reports failure"
else
  pass "Failed add: reconcile reports failure"
fi
check_exact "Failed add: 0.0.0.0/1 remains absent" "0.0.0.0/1" ""

# --- iface_ipv4_cidr -------------------------------------------------------

cat > "$IFCFG_DIR/en0" <<'EOF'
en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
	inet 192.168.1.50 netmask 0xffffff00 broadcast 192.168.1.255
	inet6 fe80::1%en0 prefixlen 64 secured scopeid 0x4
EOF
assert_eq "iface_ipv4_cidr: /24 masks host bits to 192.168.1.0/24" \
  "192.168.1.0/24" "$(iface_ipv4_cidr en0)"

cat > "$IFCFG_DIR/en1" <<'EOF'
en1: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
	inet 172.20.10.4 netmask 0xfffffff0 broadcast 172.20.10.15
EOF
assert_eq "iface_ipv4_cidr: /28 masks host bits to 172.20.10.0/28" \
  "172.20.10.0/28" "$(iface_ipv4_cidr en1)"

cat > "$IFCFG_DIR/en2" <<'EOF'
en2: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
	inet 192.168.71.200 netmask 0xfffffc00 broadcast 192.168.71.255
EOF
assert_eq "iface_ipv4_cidr: /22 masks host bits to 192.168.68.0/22" \
  "192.168.68.0/22" "$(iface_ipv4_cidr en2)"

cat > "$IFCFG_DIR/en3" <<'EOF'
en3: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
	inet 172.20.15.9 netmask 0xffff0000 broadcast 172.20.255.255
EOF
assert_eq "iface_ipv4_cidr: /16 masks host bits to 172.20.0.0/16" \
  "172.20.0.0/16" "$(iface_ipv4_cidr en3)"

cat > "$IFCFG_DIR/en4" <<'EOF'
en4: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
	inet 10.15.20.30 netmask 0xff000000 broadcast 10.255.255.255
EOF
assert_eq "iface_ipv4_cidr: /8 masks host bits to 10.0.0.0/8" \
  "10.0.0.0/8" "$(iface_ipv4_cidr en4)"

assert_eq "iface_ipv4_cidr: interface without IPv4 returns empty" \
  "" "$(iface_ipv4_cidr nosuch0 2>/dev/null || true)"

# --- has_connected_subnet_route -------------------------------------------

LAN_PRESENT="$TMP_DIR/lan-present.netstat"
cat > "$LAN_PRESENT" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            192.168.1.1        UGScg                en0
127                127.0.0.1          UCS                  lo0
192.168.1          link#4             UCS                  en0
EOF

LAN_MISSING="$TMP_DIR/lan-missing.netstat"
cat > "$LAN_MISSING" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            192.168.1.1        UGScg                en0
127                127.0.0.1          UCS                  lo0
EOF

SUBNET_172_28="$TMP_DIR/subnet-172-28.netstat"
cat > "$SUBNET_172_28" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            172.20.10.1        UGScg                en0
172.20.10/28       link#5             UCS                  en0
EOF

SUBNET_192_22="$TMP_DIR/subnet-192-22.netstat"
cat > "$SUBNET_192_22" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            192.168.68.1       UGScg                en0
192.168.68/22      link#6             UCS                  en0
EOF

SUBNET_10_8="$TMP_DIR/subnet-10-8.netstat"
cat > "$SUBNET_10_8" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            10.0.0.1           UGScg                en0
10                 link#7             UCS                  en0
EOF

SUBNET_172_16="$TMP_DIR/subnet-172-16.netstat"
cat > "$SUBNET_172_16" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            172.20.0.1         UGScg                en0
172.20             link#8             UCS                  en0
EOF

SUBNET_FULL="$TMP_DIR/subnet-full.netstat"
cat > "$SUBNET_FULL" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            192.168.1.1        UGScg                en0
192.168.1.0/24     link#4             UCS                  en0
EOF

SUBNET_NO_CU="$TMP_DIR/subnet-no-cu.netstat"
cat > "$SUBNET_NO_CU" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            192.168.1.1        UGScg                en0
192.168.1          link#4             S                    en0
EOF

FIXTURE="$LAN_PRESENT"
if has_connected_subnet_route 192.168.1.0/24 en0; then
  pass "has_connected_subnet_route: BSD shortened 192.168.1 matches /24 on en0"
else
  fail "has_connected_subnet_route: BSD shortened 192.168.1 matches /24 on en0"
fi
if has_connected_subnet_route 192.168.1.0/24 en1; then
  fail "has_connected_subnet_route: rejects route on wrong interface"
else
  pass "has_connected_subnet_route: rejects route on wrong interface"
fi
FIXTURE="$LAN_MISSING"
if has_connected_subnet_route 192.168.1.0/24 en0; then
  fail "has_connected_subnet_route: missing LAN subnet is not detected"
else
  pass "has_connected_subnet_route: missing LAN subnet is not detected"
fi
FIXTURE="$SUBNET_172_28"
if has_connected_subnet_route 172.20.10.0/28 en0; then
  pass "has_connected_subnet_route: BSD 172.20.10/28 matches /28"
else
  fail "has_connected_subnet_route: BSD 172.20.10/28 matches /28"
fi
FIXTURE="$SUBNET_192_22"
if has_connected_subnet_route 192.168.68.0/22 en0; then
  pass "has_connected_subnet_route: BSD 192.168.68/22 matches /22"
else
  fail "has_connected_subnet_route: BSD 192.168.68/22 matches /22"
fi
FIXTURE="$SUBNET_10_8"
if has_connected_subnet_route 10.0.0.0/8 en0; then
  pass "has_connected_subnet_route: BSD shortened 10 matches /8"
else
  fail "has_connected_subnet_route: BSD shortened 10 matches /8"
fi
FIXTURE="$SUBNET_172_16"
if has_connected_subnet_route 172.20.0.0/16 en0; then
  pass "has_connected_subnet_route: BSD shortened 172.20 matches /16"
else
  fail "has_connected_subnet_route: BSD shortened 172.20 matches /16"
fi
FIXTURE="$SUBNET_FULL"
if has_connected_subnet_route 192.168.1.0/24 en0; then
  pass "has_connected_subnet_route: full CIDR destination form matches"
else
  fail "has_connected_subnet_route: full CIDR destination form matches"
fi
FIXTURE="$SUBNET_NO_CU"
if has_connected_subnet_route 192.168.1.0/24 en0; then
  fail "has_connected_subnet_route: requires connected/up flag (C or U)"
else
  pass "has_connected_subnet_route: requires connected/up flag (C or U)"
fi

# --- restore_physical_lan_route -------------------------------------------

cp "$LAN_MISSING" "$TMP_DIR/restore-missing.netstat"
FIXTURE="$TMP_DIR/restore-missing.netstat"
ROUTE_MODE="normal"
: > "$ROUTE_LOG"
out="$(restore_physical_lan_route 192.168.1.0/24 en0 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then
  pass "restore_physical_lan_route: missing route after tailscale down/socket removal restored"
else
  fail "restore_physical_lan_route: missing route after tailscale down/socket removal restored (rc=$rc)"
fi
assert_eq "restore_physical_lan_route: issues route add with -cloning" \
  "add -net 192.168.1.0/24 -interface en0 -cloning" "$(cat "$ROUTE_LOG")"
if printf '%s' "$out" | grep -q 'restored missing local LAN route 192.168.1.0/24 via en0'; then
  pass "restore_physical_lan_route: logs restored local LAN route"
else
  fail "restore_physical_lan_route: logs restored local LAN route (got '$out')"
fi
if has_connected_subnet_route 192.168.1.0/24 en0; then
  pass "restore_physical_lan_route: fixture now has connected LAN subnet route"
else
  fail "restore_physical_lan_route: fixture now has connected LAN subnet route"
fi

: > "$ROUTE_LOG"
out="$(restore_physical_lan_route 192.168.1.0/24 en0 2>&1)"
rc=$?
assert_eq "restore_physical_lan_route: already-present route is a no-op" "0" "$rc"
assert_eq "restore_physical_lan_route: already-present route issues no route commands" "" "$(cat "$ROUTE_LOG")"
if printf '%s' "$out" | grep -q 'restored missing'; then
  fail "restore_physical_lan_route: already-present route does not log restore"
else
  pass "restore_physical_lan_route: already-present route does not log restore"
fi

cp "$LAN_MISSING" "$TMP_DIR/restore-fallback.netstat"
FIXTURE="$TMP_DIR/restore-fallback.netstat"
ROUTE_MODE="fail-cloning"
: > "$ROUTE_LOG"
out="$(restore_physical_lan_route 192.168.1.0/24 en0 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && has_connected_subnet_route 192.168.1.0/24 en0; then
  pass "restore_physical_lan_route: falls back when -cloning is rejected"
else
  fail "restore_physical_lan_route: falls back when -cloning is rejected (rc=$rc)"
fi
assert_eq "restore_physical_lan_route: fallback logs cloning failure then plain add" \
  "add -net 192.168.1.0/24 -interface en0 -cloning
add -net 192.168.1.0/24 -interface en0" "$(cat "$ROUTE_LOG")"

cp "$LAN_MISSING" "$TMP_DIR/restore-no-ipv4.netstat"
FIXTURE="$TMP_DIR/restore-no-ipv4.netstat"
ROUTE_MODE="normal"
: > "$ROUTE_LOG"
restore_physical_lan_route 192.168.1.0/24 nosuch0 >/dev/null 2>&1 || true
assert_eq "restore_physical_lan_route: skips interface without IPv4" "" "$(cat "$ROUTE_LOG")"
restore_physical_lan_route "" en0 >/dev/null 2>&1 || true
assert_eq "restore_physical_lan_route: skips empty CIDR" "" "$(cat "$ROUTE_LOG")"

# --- colliding subnet split helpers --------------------------------------

check_split() { # label cidr expected
  local label="$1" cidr="$2" expected="$3" got rc
  got="$(cidr_split_halves "$cidr" 2>/dev/null)"
  rc=$?
  if [ "$rc" -eq 0 ] && [ "$got" = "$expected" ]; then
    pass "$label"
  else
    fail "$label (expected '$expected', got rc=$rc out='$got')"
  fi
}

check_split_reject() { # label cidr
  local label="$1" cidr="$2" got rc
  got="$(cidr_split_halves "$cidr" 2>/dev/null)"
  rc=$?
  if [ "$rc" -ne 0 ] && [ -z "$got" ]; then
    pass "$label"
  else
    fail "$label (expected failure/empty, got rc=$rc out='$got')"
  fi
}

check_split "cidr_split_halves: /24 splits into two /25 halves" 192.168.1.0/24 \
  $'192.168.1.0/25\n192.168.1.128/25'
check_split "cidr_split_halves: /16 splits into two /17 halves" 10.0.0.0/16 \
  $'10.0.0.0/17\n10.0.128.0/17'
check_split "cidr_split_halves: /28 splits into two /29 halves" 172.20.10.0/28 \
  $'172.20.10.0/29\n172.20.10.8/29'
check_split "cidr_split_halves: /22 splits into two /23 halves" 192.168.68.0/22 \
  $'192.168.68.0/23\n192.168.70.0/23'
check_split "cidr_split_halves: normalizes non-zero host bits (/24)" 192.168.1.145/24 \
  $'192.168.1.0/25\n192.168.1.128/25'
check_split "cidr_split_halves: normalizes non-zero host bits (/28)" 172.20.10.9/28 \
  $'172.20.10.0/29\n172.20.10.8/29'
check_split_reject "cidr_split_halves: rejects /32" 192.168.1.1/32
check_split_reject "cidr_split_halves: rejects /0" 0.0.0.0/0
check_split_reject "cidr_split_halves: rejects missing prefix" 192.168.1.0
check_split_reject "cidr_split_halves: rejects octet > 255" 192.168.1.300/24
check_split_reject "cidr_split_halves: rejects prefix > 32" 192.168.1.0/33
check_split_reject "cidr_split_halves: rejects non-numeric input" not-a-cidr
check_split_reject "cidr_split_halves: rejects empty input" ""

# --- primary route / prefs parsing ---------------------------------------

STATUS_FIXTURE='{"Peer":{"nodekey:aa":{"Online":true,"HostName":"homelab","PrimaryRoutes":["192.168.1.0/24","fd7a:115c:a1e0::/48"]},"nodekey:bb":{"Online":false,"PrimaryRoutes":["10.0.0.0/16"]},"nodekey:cc":{"Online":true,"PrimaryRoutes":["172.20.10.9/28"]}}}'
assert_eq "status_primary_routes_ipv4: online peer IPv4 CIDRs only, normalized" \
  "172.20.10.0/28 192.168.1.0/24" \
  "$(printf '%s' "$STATUS_FIXTURE" | status_primary_routes_ipv4 | sort | tr '\n' ' ' | sed 's/ $//')"
assert_eq "status_primary_routes_ipv4: missing Peer field returns empty" \
  "" "$(printf '%s' '{"BackendState":"Stopped"}' | status_primary_routes_ipv4)"
assert_eq "field parses prefs RouteAll" "true" \
  "$(printf '%s' '{"RouteAll":true,"ExitNodeAllowLANAccess":false}' | field RouteAll)"
assert_eq "field parses prefs ExitNodeAllowLANAccess" "false" \
  "$(printf '%s' '{"RouteAll":true,"ExitNodeAllowLANAccess":false}' | field ExitNodeAllowLANAccess)"

# --- colliding subnet split-route management ------------------------------

cat > "$IFCFG_DIR/utun7" <<'EOF'
utun7: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1380
	inet 100.66.26.29 --> 100.66.26.29 netmask 0xffffffff
EOF
cat > "$IFCFG_DIR/utun9" <<'EOF'
utun9: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1380
	inet 100.66.26.30 --> 100.66.26.30 netmask 0xffffffff
EOF

COLLIDE_BASE="$TMP_DIR/collide-base.netstat"
cat > "$COLLIDE_BASE" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            192.168.1.1        UGScg                en0
127                127.0.0.1          UCS                  lo0
192.168.1          link#4             UCS                  en0
192.168.1.1/32     link#4             UCS                  en0
192.168.1.50/32    link#4             UCS                  en0
EOF

COLLIDE_NO_GW="$TMP_DIR/collide-no-gw.netstat"
cat > "$COLLIDE_NO_GW" <<'EOF'
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            192.168.1.1        UGScg                en0
127                127.0.0.1          UCS                  lo0
192.168.1          link#4             UCS                  en0
192.168.1.50/32    link#4             UCS                  en0
EOF

reset_colliding() {
  local src="$1"
  cp "$src" "$TMP_DIR/collide-current.netstat" || exit 1
  FIXTURE="$TMP_DIR/collide-current.netstat"
  ROUTE_MODE="${2:-normal}"
  : > "$ROUTE_LOG"
  owned_subnet_routes=""
  owned_subnet_if=""
  owned_subnet_cidr=""
  owned_subnet_gw_route=""
  owned_subnet_gw_if=""
  saved_uplink_gw="192.168.1.1"
  saved_uplink_if="en0"
  saved_uplink_subnet="192.168.1.0/24"
}

OUT_FILE="$TMP_DIR/colliding-out"
SYNC_RC=0
SYNC_OUT=""
run_sync() {
  sync_colliding_subnet_routes "$@" >"$OUT_FILE" 2>&1
  SYNC_RC=$?
  SYNC_OUT="$(cat "$OUT_FILE")"
}

# Install both /25 halves when the local LAN subnet is also a PrimaryRoute;
# preserve the pre-existing /24 and gateway /32 on en0.
reset_colliding "$COLLIDE_BASE"
run_sync utun7 "10.0.0.0/24 192.168.1.0/24" true false Running
out="$SYNC_OUT"
rc="$SYNC_RC"
if [ "$rc" -eq 0 ]; then
  pass "colliding sync: install succeeds when gateway /32 is already pinned"
else
  fail "colliding sync: install succeeds when gateway /32 is already pinned (rc=$rc out='$out')"
fi
assert_eq "colliding sync: installs both /25 halves via Tailscale utun7" \
  "add -net 192.168.1.0/25 -interface utun7
add -net 192.168.1.128/25 -interface utun7" "$(cat "$ROUTE_LOG")"
assert_eq "colliding sync: first half route points to utun7" "utun7" "$(route_cidr_if 192.168.1.0/25 || true)"
assert_eq "colliding sync: second half route points to utun7" "utun7" "$(route_cidr_if 192.168.1.128/25 || true)"
if has_connected_subnet_route 192.168.1.0/24 en0; then
  pass "colliding sync: original physical /24 route is never deleted"
else
  fail "colliding sync: original physical /24 route is never deleted"
fi
if host_route_on_if 192.168.1.1 en0; then
  pass "colliding sync: existing 192.168.1.1/32 gateway route is preserved"
else
  fail "colliding sync: existing 192.168.1.1/32 gateway route is preserved"
fi
assert_eq "colliding sync: pre-existing gateway route is not claimed as owned" "" "$owned_subnet_gw_route"
assert_eq "colliding sync: ownership tracks both halves" \
  "192.168.1.0/25 192.168.1.128/25" "$(echo $owned_subnet_routes)"
assert_eq "colliding sync: ownership records ts_if and colliding CIDR" \
  "utun7 192.168.1.0/24" "$owned_subnet_if $owned_subnet_cidr"
if printf '%s' "$out" | grep -q 'installed colliding subnet split 192.168.1.0/25 via utun7 (gateway 192.168.1.1 pinned on en0)'; then
  pass "colliding sync: logs clear install message with pinned gateway"
else
  fail "colliding sync: logs clear install message with pinned gateway (got '$out')"
fi

# Repeated tick is idempotent: no route commands, no duplicate install log.
: > "$ROUTE_LOG"
run_sync utun7 "10.0.0.0/24 192.168.1.0/24" true false Running
out="$SYNC_OUT"
rc="$SYNC_RC"
assert_eq "colliding sync: idempotent repeat tick succeeds" "0" "$rc"
assert_eq "colliding sync: idempotent repeat tick issues no route commands" "" "$(cat "$ROUTE_LOG")"
if printf '%s' "$out" | grep -q 'installed colliding subnet split'; then
  fail "colliding sync: idempotent repeat tick does not re-log install"
else
  pass "colliding sync: idempotent repeat tick does not re-log install"
fi

# Cleanup preserves the pre-existing gateway /32 route.
: > "$ROUTE_LOG"
cleanup_colliding_subnet_routes >"$OUT_FILE" 2>&1
out="$(cat "$OUT_FILE")"
assert_eq "cleanup colliding: removes only the two owned /25 halves" \
  "delete -net 192.168.1.0/25 -interface utun7
delete -net 192.168.1.128/25 -interface utun7" "$(cat "$ROUTE_LOG")"
assert_eq "cleanup colliding: /25 routes removed from routing table" "" "$(route_cidr_if 192.168.1.0/25 2>/dev/null || true)"
assert_eq "cleanup colliding: other /25 route removed from routing table" "" "$(route_cidr_if 192.168.1.128/25 2>/dev/null || true)"
if host_route_on_if 192.168.1.1 en0; then
  pass "cleanup colliding: pre-existing gateway /32 route is left untouched"
else
  fail "cleanup colliding: pre-existing gateway /32 route is left untouched"
fi
assert_eq "cleanup colliding: ownership state cleared" "|||" "$owned_subnet_routes|$owned_subnet_if|$owned_subnet_cidr|$owned_subnet_gw_route"

# Missing gateway /32: watchdog installs one, verifies it, and removes it on cleanup.
reset_colliding "$COLLIDE_NO_GW"
run_sync utun7 "192.168.1.0/24" true false Running
out="$SYNC_OUT"
rc="$SYNC_RC"
if [ "$rc" -eq 0 ] && host_route_on_if 192.168.1.1 en0; then
  pass "colliding sync: installs missing gateway /32 on en0 before halves"
else
  fail "colliding sync: installs missing gateway /32 on en0 before halves (rc=$rc out='$out')"
fi
assert_eq "colliding sync: gateway add precedes both half additions" \
  "add -host 192.168.1.1 -interface en0
add -net 192.168.1.0/25 -interface utun7
add -net 192.168.1.128/25 -interface utun7" "$(cat "$ROUTE_LOG")"
assert_eq "colliding sync: watchdog-added gateway /32 is recorded as owned" \
  "192.168.1.1 en0" "$owned_subnet_gw_route $owned_subnet_gw_if"
: > "$ROUTE_LOG"
cleanup_colliding_subnet_routes >/dev/null 2>&1
assert_eq "cleanup colliding: removes watchdog-added gateway /32 after halves" \
  "delete -net 192.168.1.0/25 -interface utun7
delete -net 192.168.1.128/25 -interface utun7
delete -host 192.168.1.1" "$(cat "$ROUTE_LOG")"
if host_route_on_if 192.168.1.1 en0; then
  fail "cleanup colliding: watchdog-added gateway /32 route is removed"
else
  pass "cleanup colliding: watchdog-added gateway /32 route is removed"
fi

# Gateway cannot be pinned: abort without installing either half.
reset_colliding "$COLLIDE_NO_GW" fail-host-add
run_sync utun7 "192.168.1.0/24" true false Running
out="$SYNC_OUT"
rc="$SYNC_RC"
if [ "$rc" -ne 0 ]; then
  pass "colliding sync: refuses install when gateway /32 cannot be pinned"
else
  fail "colliding sync: refuses install when gateway /32 cannot be pinned (rc=$rc out='$out')"
fi
assert_eq "colliding sync: failed gateway pin attempts no /25 route adds" \
  "add -host 192.168.1.1 -interface en0" "$(cat "$ROUTE_LOG")"
assert_eq "colliding sync: no split halves exist after gateway guard abort" \
  "|" "$(route_cidr_if 192.168.1.0/25 2>/dev/null || true)|$(route_cidr_if 192.168.1.128/25 2>/dev/null || true)"
assert_eq "colliding sync: ownership empty after gateway guard abort" "|||" "$owned_subnet_routes|$owned_subnet_if|$owned_subnet_cidr|$owned_subnet_gw_route"
if printf '%s' "$out" | grep -q 'colliding subnet split aborted: gateway 192.168.1.1 is not pinned on en0'; then
  pass "colliding sync: logs gateway guard abort"
else
  fail "colliding sync: logs gateway guard abort (got '$out')"
fi

# Cleanup triggers: ExitNodeAllowLANAccess=true, RouteAll=false, PrimaryRoutes drop.
for trigger in exit_allow_lan route_all primary_drop; do
  reset_colliding "$COLLIDE_BASE"
  sync_colliding_subnet_routes utun7 "192.168.1.0/24" true false Running >/dev/null 2>&1
  : > "$ROUTE_LOG"
  case "$trigger" in
    exit_allow_lan)
      sync_colliding_subnet_routes utun7 "192.168.1.0/24" true true Running >/dev/null 2>&1 ;;
    route_all)
      sync_colliding_subnet_routes utun7 "192.168.1.0/24" false false Running >/dev/null 2>&1 ;;
    primary_drop)
      sync_colliding_subnet_routes utun7 "10.0.0.0/24" true false Running >/dev/null 2>&1 ;;
  esac
  assert_eq "colliding cleanup ($trigger): both /25 halves removed" "|" \
    "$(route_cidr_if 192.168.1.0/25 2>/dev/null || true)|$(route_cidr_if 192.168.1.128/25 2>/dev/null || true)"
  assert_eq "colliding cleanup ($trigger): ownership cleared" "|||" \
    "$owned_subnet_routes|$owned_subnet_if|$owned_subnet_cidr|$owned_subnet_gw_route"
  if host_route_on_if 192.168.1.1 en0 && [ "$(grep -c 'delete -host' "$ROUTE_LOG")" -eq 0 ]; then
    pass "colliding cleanup ($trigger): pre-existing gateway /32 preserved"
  else
    fail "colliding cleanup ($trigger): pre-existing gateway /32 preserved"
  fi
done

# Cleanup when ts_if changes: old halves removed from utun7, new halves on utun9.
reset_colliding "$COLLIDE_BASE"
sync_colliding_subnet_routes utun7 "192.168.1.0/24" true false Running >/dev/null 2>&1
: > "$ROUTE_LOG"
run_sync utun9 "192.168.1.0/24" true false Running
out="$SYNC_OUT"
rc="$SYNC_RC"
assert_eq "colliding sync: ts_if change succeeds" "0" "$rc"
assert_eq "colliding sync: ts_if change removes old halves then adds on new utun" \
  "delete -net 192.168.1.0/25 -interface utun7
delete -net 192.168.1.128/25 -interface utun7
add -net 192.168.1.0/25 -interface utun9
add -net 192.168.1.128/25 -interface utun9" "$(cat "$ROUTE_LOG")"
assert_eq "colliding sync: ts_if change moves routes to utun9" "utun9 utun9" \
  "$(route_cidr_if 192.168.1.0/25 || true) $(route_cidr_if 192.168.1.128/25 || true)"
assert_eq "colliding sync: ts_if change updates ownership" "utun9" "$owned_subnet_if"
if host_route_on_if 192.168.1.1 en0; then
  pass "colliding sync: ts_if change preserves existing gateway /32"
else
  fail "colliding sync: ts_if change preserves existing gateway /32"
fi

# Cleanup when saved_uplink_subnet changes: old halves removed, new collision installed.
reset_colliding "$COLLIDE_BASE"
sync_colliding_subnet_routes utun7 "192.168.1.0/24" true false Running >/dev/null 2>&1
saved_uplink_subnet="10.0.0.0/24"
: > "$ROUTE_LOG"
run_sync utun7 "10.0.0.0/24" true false Running
out="$SYNC_OUT"
rc="$SYNC_RC"
assert_eq "colliding sync: uplink subnet change succeeds" "0" "$rc"
assert_eq "colliding sync: uplink subnet change removes old halves and installs new ones" \
  "delete -net 192.168.1.0/25 -interface utun7
delete -net 192.168.1.128/25 -interface utun7
add -net 10.0.0.0/25 -interface utun7
add -net 10.0.0.128/25 -interface utun7" "$(cat "$ROUTE_LOG")"
assert_eq "colliding sync: uplink subnet change updates ownership CIDR" "10.0.0.0/24" "$owned_subnet_cidr"
assert_eq "colliding sync: old halves gone after uplink subnet change" "|" \
  "$(route_cidr_if 192.168.1.0/25 2>/dev/null || true)|$(route_cidr_if 192.168.1.128/25 2>/dev/null || true)"
assert_eq "colliding sync: new halves active after uplink subnet change" "utun7 utun7" \
  "$(route_cidr_if 10.0.0.0/25 || true) $(route_cidr_if 10.0.0.128/25 || true)"

# Cleanup via cleanup() on disconnect/quit removes halves and watchdog-added gw.
XRAY_STATE_DIR="$TMP_DIR/xray"
XRAY_STATE_FILE="$XRAY_STATE_DIR/state.json"
XRAY_MARKER_FILE="$XRAY_STATE_DIR/routes-ready.json"
reset_colliding "$COLLIDE_NO_GW"
sync_colliding_subnet_routes utun7 "192.168.1.0/24" true false Running >/dev/null 2>&1
: > "$ROUTE_LOG"
cleanup >/dev/null 2>&1
assert_eq "cleanup(): disconnect/quit removes split halves and owned gateway /32" \
  "delete -net 192.168.1.0/25 -interface utun7
delete -net 192.168.1.128/25 -interface utun7
delete -host 192.168.1.1" "$(cat "$ROUTE_LOG")"
assert_eq "cleanup(): disconnect/quit leaves no owned subnet state" "||||" \
  "$owned_subnet_routes|$owned_subnet_if|$owned_subnet_cidr|$owned_subnet_gw_route|$owned_subnet_gw_if"
assert_eq "cleanup(): disconnect/quit leaves no split routes installed" "|" \
  "$(route_cidr_if 192.168.1.0/25 2>/dev/null || true)|$(route_cidr_if 192.168.1.128/25 2>/dev/null || true)"

# --- Xray TUN outer mode state parsing / marker ---------------------------

XRAY_STATE_DIR="$TMP_DIR/xray-mode"
XRAY_STATE_FILE="$XRAY_STATE_DIR/state.json"
XRAY_MARKER_FILE="$XRAY_STATE_DIR/routes-ready.json"
mkdir -p "$XRAY_STATE_DIR"
cat > "$XRAY_STATE_FILE" <<'EOF'
{"enabled":true,"state":"running","tun":{"ipv4Gateways":["172.19.0.1/30"],"ipv6Gateways":["fdfe:dcba:9876::1/126"]}}
EOF
read_xray_state
assert_eq "Xray TUN mode: enabled running state and gateways parsed" \
  "true running 172.19.0.1/30 fdfe:dcba:9876::1/126" \
  "$xray_enabled $xray_state ${xray_gw4:-} ${xray_gw6:-}"
cat > "$XRAY_STATE_FILE" <<'EOF'
{"enabled":true,"state":"disabled"}
EOF
read_xray_state
assert_eq "Xray TUN mode: disabled state is not active" "false disabled" "$xray_enabled $xray_state"
if write_xray_marker utun7 1700000000 && grep -q '"xrayInterface":"utun7"' "$XRAY_MARKER_FILE"; then
  pass "Xray TUN mode: routes-ready marker records the active Xray interface"
else
  fail "Xray TUN mode: routes-ready marker records the active Xray interface"
fi
rm -f "$XRAY_MARKER_FILE"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
