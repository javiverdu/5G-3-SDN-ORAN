#!/usr/bin/env bash
# =============================================================================
# A1 — Host preparation and verification (Scenario A gate 1).
#
# Proves that Mininet can build a topology, that Open vSwitch can create and
# remove bridges, and that the data path forwards with zero loss.
#
# Must run as root (Mininet requirement):  sudo ./verify-a1.sh
# Writes results/a1-environment.txt and exits non-zero if any check fails.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/a1-environment.txt"
mkdir -p "$ROOT/results"

if [[ $(id -u) -ne 0 ]]; then
    echo "[a1] must run as root: sudo $0" >&2
    exit 2
fi

exec > >(tee "$OUT") 2>&1

FAILS=0
ok()   { printf '[ok]   %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*"; FAILS=$((FAILS + 1)); }
hdr()  { printf '\n### %s\n' "$*"; }

printf '# A1 — host preparation and verification\n# generated: %s\n# host: %s\n' \
    "$(date -Is)" "$(hostname)"

hdr "versions"
for cmd in mn ovs-vsctl ovs-ofctl ovs-appctl iperf3 tcpdump tc; do
    printf '%-12s %s\n' "$cmd" "$(command -v "$cmd" || echo MISSING)"
done
printf '%-12s %s\n' "mininet" "$(mn --version 2>&1 | head -1)"
printf '%-12s %s\n' "ovs" "$(ovs-vsctl --version 2>&1 | head -1)"
printf '%-12s %s\n' "iperf3" "$(iperf3 --version 2>&1 | head -1)"
printf '%-12s %s\n' "tcpdump" "$(tcpdump --version 2>&1 | head -1)"
printf '%-12s %s\n' "python3" "$(/usr/bin/python3 -V 2>&1)"
printf '%-12s %s\n' "kernel" "$(uname -r)"

hdr "services and kernel module"
for svc in ovsdb-server ovs-vswitchd; do
    state=$(systemctl is-active "$svc" 2>&1)
    [[ "$state" == "active" ]] && ok "$svc active" || fail "$svc is $state"
done
# Capture first: `lsmod | grep -q` gets SIGPIPE from grep -q and, under
# `set -o pipefail`, the pipeline would report 141 even on a successful match.
MODULES=$(lsmod)
if grep -qw openvswitch <<<"$MODULES"; then
    ok "openvswitch module loaded: $(awk '$1=="openvswitch"{print $2" refs"}' <<<"$MODULES")"
else
    fail "openvswitch module not loaded"
fi

hdr "clean slate before the test"
mn -c >/dev/null 2>&1 || true
if [[ -z "$(ovs-vsctl list-br 2>/dev/null)" ]]; then
    ok "no OVS bridges before the test"
else
    fail "pre-existing OVS bridges: $(ovs-vsctl list-br | tr '\n' ' ')"
fi

hdr "OVS bridge create / delete"
if ovs-vsctl add-br br-a1-test 2>&1; then
    ok "br-a1-test created"
else
    fail "could not create br-a1-test"
fi
if ovs-vsctl br-exists br-a1-test; then
    ok "br-a1-test visible to ovs-vsctl"
else
    fail "br-a1-test not visible after creation"
fi
if ovs-vsctl del-br br-a1-test 2>&1; then
    ok "br-a1-test deleted"
else
    fail "could not delete br-a1-test"
fi
if ovs-vsctl br-exists br-a1-test; then
    fail "br-a1-test still present after delete"
else
    ok "br-a1-test gone after delete"
fi

hdr "Mininet basic topology (OVS kernel switch, Mininet's internal controller)"
A1_LOG=$(mktemp)
if mn --switch ovsk --test pingall 2>&1 | tee "$A1_LOG"; then
    if grep -qE 'Results: 0% dropped' "$A1_LOG"; then
        ok "pingall 0% dropped"
    else
        fail "pingall did not report 0% dropped"
    fi
else
    fail "mn --test pingall exited non-zero"
fi
rm -f "$A1_LOG"

hdr "cleanup after the test"
mn -c >/dev/null 2>&1 || true
if [[ -z "$(ovs-vsctl list-br 2>/dev/null)" ]]; then
    ok "no OVS bridges left"
else
    fail "leftover OVS bridges: $(ovs-vsctl list-br | tr '\n' ' ')"
fi
if pgrep -af '/usr/bin/mn|ovs-testcontroller' >/dev/null 2>&1; then
    fail "stale mininet/controller processes: $(pgrep -af '/usr/bin/mn|ovs-testcontroller' | tr '\n' ' ')"
else
    ok "no stale mininet/controller processes"
fi
LEFTOVER=$(ip -o link show 2>/dev/null | awk -F': ' '{print $2}' | grep -E '^(s[0-9]+|h[0-9]+)(-eth[0-9]+)?$' || true)
if [[ -z "$LEFTOVER" ]]; then
    ok "no leftover Mininet interfaces"
else
    fail "leftover interfaces: $(echo "$LEFTOVER" | tr '\n' ' ')"
fi

printf '\n### verdict\n'
if [[ $FAILS -eq 0 ]]; then
    echo "A1 PASS"
    exit 0
else
    echo "A1 FAIL ($FAILS check(s) failed)"
    exit 1
fi
