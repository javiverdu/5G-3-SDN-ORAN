#!/usr/bin/env bash
# =============================================================================
# A2 — Two-host OVS baseline without an external controller (Scenario A gate 2).
#
# Creates s1 with h1 and h2 in OVS standalone/bridge mode, proves connectivity
# with zero loss, then tears everything down and proves the host is clean.
#
# Must run as root:  sudo ./verify-a2.sh
# Writes results/a2-baseline.txt and exits non-zero if any check fails.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/a2-baseline.txt"
mkdir -p "$ROOT/results"

if [[ $(id -u) -ne 0 ]]; then
    echo "[a2] must run as root: sudo $0" >&2
    exit 2
fi

exec > >(tee "$OUT") 2>&1

FAILS=0
ok()   { printf '[ok]   %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*"; FAILS=$((FAILS + 1)); }
hdr()  { printf '\n### %s\n' "$*"; }

printf '# A2 — two-host OVS baseline without external controller\n# generated: %s\n# host: %s\n' \
    "$(date -Is)" "$(hostname)"

hdr "clean slate"
mn -c >/dev/null 2>&1 || true
[[ -z "$(ovs-vsctl list-br 2>/dev/null)" ]] && ok "no OVS bridges" || fail "pre-existing bridges"

hdr "controller check before the run"
# Capture first: a `| grep -q` pipeline would die with SIGPIPE (141) under
# pipefail as soon as grep matches. Fall back to /proc/net/tcp when sock_diag
# is unavailable.
port_listening() {
    local port="$1" hex out
    hex=$(printf '%04X' "$port")
    out=$(ss -ltn 2>/dev/null || true)
    grep -qE ":${port}\\b" <<<"$out" && return 0
    awk -v hex="$hex" 'FNR>1 && $4=="0A" { n=split($2,a,":"); if (toupper(a[n])==hex) found=1 } END { exit !found }' \
        /proc/net/tcp /proc/net/tcp6 2>/dev/null
}
if port_listening 6633 || port_listening 6653; then
    fail "something is already listening on 6633/6653"
else
    ok "no controller listening on 6633/6653"
fi

hdr "two-host OVS standalone topology (no external controller)"
A2_LOG=$(mktemp)
if mn --topo single,2 --switch ovsbr --controller none --test pingall 2>&1 | tee "$A2_LOG"; then
    if grep -qE 'Results: 0% dropped' "$A2_LOG"; then
        ok "pingall 0% dropped without a controller"
    else
        fail "pingall did not report 0% dropped"
    fi
else
    fail "mn --test pingall exited non-zero"
fi
rm -f "$A2_LOG"

hdr "cleanup and residue checks"
mn -c >/dev/null 2>&1 || true
[[ -z "$(ovs-vsctl list-br 2>/dev/null)" ]] && ok "no OVS bridges left" || fail "leftover bridges: $(ovs-vsctl list-br | tr '\n' ' ')"
pgrep -af '/usr/bin/mn|ovs-testcontroller' >/dev/null 2>&1 && fail "stale processes" || ok "no stale mininet processes"
LEFTOVER=$(ip -o link show 2>/dev/null | awk -F': ' '{print $2}' | grep -E '^(s[0-9]+|h[0-9]+)(-eth[0-9]+)?$' || true)
[[ -z "$LEFTOVER" ]] && ok "no leftover interfaces" || fail "leftover interfaces: $(echo "$LEFTOVER" | tr '\n' ' ')"
[[ -z "$(ovs-vsctl list-ifaces s1 2>/dev/null)" ]] && ok "no ports left on a stale s1" || fail "stale s1 ports"

printf '\n### verdict\n'
if [[ $FAILS -eq 0 ]]; then
    echo "A2 PASS"
    exit 0
else
    echo "A2 FAIL ($FAILS check(s) failed)"
    exit 1
fi
