#!/usr/bin/env bash
# =============================================================================
# B2 — Scenario B RAN network and foundational containers gate.
#
# Checks: ran-net subnet + addresses of the three containers; gNB multi-homed
# on ran-net/N2/N3; xApp addresses .31-.34 unassigned; gNB reaches AMF (N2)
# and UPF (N3) with bounded ICMP captures; RAN containers reach each other.
# Writes results/b2-ran-network.txt.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/b2-ran-network.txt"
mkdir -p "$ROOT/results"
exec > >(tee "$OUT") 2>&1

FAILS=0
ok()   { printf '[ok]   %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*"; FAILS=$((FAILS + 1)); }
hdr()  { printf '\n### %s\n' "$*"; }
check_contains() {
    local text="$1" needle="$2" msg="$3"
    if grep -qF -- "$needle" <<<"$text"; then ok "$msg"; else fail "$msg -> missing '$needle'"; fi
}

printf '# B2 — Scenario B RAN network project3-ric-lab_ran-net 10.20.11.0/24\n# generated: %s\n# host: %s\n' \
    "$(date -Is)" "$(hostname)"

hdr "ran network"
sub=$(docker network inspect project3-ric-lab_ran-net --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>/dev/null)
if [[ "$sub" == "10.20.11.0/24" ]]; then ok "project3-ric-lab_ran-net subnet 10.20.11.0/24"; else fail "ran-net subnet expected 10.20.11.0/24 got '$sub'"; fi
nets=$(docker network inspect project3-ric-lab_ran-net --format '{{range .Containers}}{{.Name}} {{end}}' 2>/dev/null)
printf '# containers on ran-net: %s\n' "$nets"

hdr "containers"
for c in p3-flexric p3-gnb p3-srsue; do
    state=$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)
    if [[ "$state" == "true" ]]; then ok "$c running"; else fail "$c not running (state=${state:-missing})"; fi
done

hdr "addresses"
addr() { docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}}={{$v.IPAddress}} {{end}}' "$1" 2>/dev/null; }
check_addr() {
    local text
    text=$(addr "$1")
    if grep -qF -- "$2=$3" <<<"$text"; then ok "$1 on $2 has $3"; else fail "$1 on $2 expected $3 (got: $text)"; fi
}
check_addr p3-gnb project3-ric-lab_ran-net 10.20.11.10
check_addr p3-gnb project3-ric-lab_n2-net 10.20.2.11
check_addr p3-gnb project3-ric-lab_n3-net 10.20.3.11
check_addr p3-srsue project3-ric-lab_ran-net 10.20.11.20
check_addr p3-flexric project3-ric-lab_ran-net 10.20.11.30
printf '# gnb networks: %s\n' "$(addr p3-gnb)"

hdr "xApp addresses .31-.34 reserved (unassigned)"
reserved_used=""
for ip in 10.20.11.31 10.20.11.32 10.20.11.33 10.20.11.34; do
    if grep -qF -- "=$ip" <<<"$(addr p3-gnb) $(addr p3-srsue) $(addr p3-flexric)"; then
        reserved_used+="$ip "
    fi
done
if [[ -z "$reserved_used" ]]; then ok "10.20.11.31-34 are not assigned to any B2 container"; else fail "reserved xApp addresses in use: $reserved_used"; fi

hdr "gNB reaches AMF (N2) and UPF (N3)"
gnb_probe() {
    local label=$1 target=$2 src_ip=$3
    local out
    out=$(docker exec p3-gnb sh -c \
        "IF=\$(ip -o addr show | awk '/${src_ip//./\\.}/{print \$2}'); tcpdump -i \$IF -nn -l -c 4 icmp > /tmp/cap.txt 2>&1 & TP=\$!; sleep 0.6; ping -c 2 -W 1 $target > /tmp/ping.txt 2>&1; sleep 0.3; wait \$TP; cat /tmp/cap.txt; cat /tmp/ping.txt" 2>&1 || true)
    printf '%s\n' "$out" | sed "s/^/# [$label] /"
    if grep -q 'echo request' <<<"$out" && grep -q '0% packet loss' <<<"$out"; then
        ok "$label: gNB $src_ip -> $target ICMP echo and bounded capture"
    else
        fail "$label: gNB $src_ip -> $target probe/capture failed"
    fi
}
gnb_probe "N2" 10.20.2.12 10.20.2.11
gnb_probe "N3" 10.20.3.14 10.20.3.11

hdr "RAN plane reachability"
ran_ping() {
    local label=$1 from=$2 target=$3
    if docker exec "$from" ping -c 2 -W 1 "$target" >/dev/null 2>&1; then
        ok "$label: $from -> $target reachable"
    else
        fail "$label: $from -> $target unreachable"
    fi
}
ran_ping "E2 path" p3-flexric 10.20.11.10
ran_ping "RAN F1/UE path" p3-srsue 10.20.11.10
ran_ping "xApp path" p3-srsue 10.20.11.30

hdr "verdict"
if [[ $FAILS -eq 0 ]]; then
    echo "B2 PASS"
    exit 0
else
    echo "B2 FAIL ($FAILS check(s) failed)"
    exit 1
fi
