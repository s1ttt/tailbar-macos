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
      return dest == prefix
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
  esac
  case "$op" in
    add)
      case "$prefix" in
        0.0.0.0/1) printf '0/1                link#99            UScg                %s\n' "$iface" >> "$FIXTURE" ;;
        128.0.0.0/1) printf '128.0/1            link#99            UScg                %s\n' "$iface" >> "$FIXTURE" ;;
        *) printf '%-18s link#99            UScg                %s\n' "$prefix" "$iface" >> "$FIXTURE" ;;
      esac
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

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
