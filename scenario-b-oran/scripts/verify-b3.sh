#!/usr/bin/env bash
# =============================================================================
# B3 — FlexRIC Near-RT RIC gate.
#
# Checks: nearRT-RIC process, config IP 10.20.11.30, E2 SCTP 36421 and E42
# 36422 listeners, KPM v3.00 (id 2) and RC v1.03 (id 3) service models loaded,
# E2 Setup Request received by the RIC and answered by the gNB, both RAN
# functions accepted and the SCTP association established.
#
# Note: the E2 Setup exchange needs the gNB E2 agent (B4 service); B3 and B4
# are brought up together in the same compose file, so this gate reads both
# logs. Writes results/b3-flexric.txt.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/b3-flexric.txt"
mkdir -p "$ROOT/results"
exec > >(tee "$OUT") 2>&1

FAILS=0
ok()   { printf '[ok]   %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*"; FAILS=$((FAILS + 1)); }
note() { printf '[note] %s\n' "$*"; }
hdr()  { printf '\n### %s\n' "$*"; }
check_contains() {
    local text="$1" needle="$2" msg="$3"
    if grep -qF -- "$needle" <<<"$text"; then ok "$msg"; else fail "$msg -> missing '$needle'"; fi
}

printf '# B3 — FlexRIC Near-RT RIC (E2AP v3.01, KPM v3.00, RC v1.03)\n# generated: %s\n# host: %s\n' \
    "$(date -Is)" "$(hostname)"

hdr "container and process"
state=$(docker inspect -f '{{.State.Running}}' p3-flexric 2>/dev/null)
if [[ "$state" == "true" ]]; then ok "p3-flexric running"; else fail "p3-flexric not running (state=${state:-missing})"; fi
proc=$(docker exec p3-flexric pgrep -a nearRT-RIC 2>/dev/null || true)
check_contains "$proc" "nearRT-RIC" "nearRT-RIC process alive"
printf '%s\n' "$proc" | sed 's/^/# /'

hdr "flexric configuration"
conf=$(docker exec p3-flexric cat /etc/flexric/flexric.conf 2>/dev/null || true)
check_contains "$conf" "NEAR_RIC_IP = 10.20.11.30" "config binds NEAR_RIC_IP 10.20.11.30"

hdr "listeners (E2 36421, E42 36422)"
sctp=$(docker exec p3-flexric ss -lSn 2>/dev/null || true)
check_contains "$sctp" "10.20.11.30:36421" "E2 SCTP listener on 10.20.11.30:36421"
all_s=$(docker exec p3-flexric ss -aS -n 2>/dev/null || true)
check_contains "$all_s" "10.20.11.30:36422" "E42 listener on 10.20.11.30:36422"
tcp=$(docker exec p3-flexric ss -ltn 2>/dev/null || true)
if grep -qF '10.20.11.30:36422' <<<"$tcp"; then
    ok "E42 listener is TCP"
else
    if grep -qF '10.20.11.30:36422' <<<"$sctp"; then
        ok "E42 listener 10.20.11.30:36422 is SCTP (documented: FlexRIC 1f04cc5 binds E42 with SOCK_SEQPACKET/IPPROTO_SCTP; see docs/architecture.md)"
    else
        fail "E42 listener transport not identified on 10.20.11.30:36422"
    fi
fi

hdr "service models loaded"
libs=$(docker exec p3-flexric ls /usr/local/lib/flexric 2>/dev/null || true)
check_contains "$libs" "libkpm_sm.so" "libkpm_sm.so present"
check_contains "$libs" "librc_sm.so" "librc_sm.so present"
riclog=$(docker logs p3-flexric 2>&1 || true)
check_contains "$riclog" "Loading SM ID = 2 with def = ORAN-E2SM-KPM-v03.00" "KPM v3.00 loaded as service model id 2"
check_contains "$riclog" "Loading SM ID = 3 with def = ORAN-E2SM-RC-v01.0" "RC v1.03 loaded as service model id 3"
check_contains "$riclog" "nearRT-RIC IP Address = 10.20.11.30, PORT = 36421" "RIC binds E2 on 10.20.11.30:36421"
check_contains "$riclog" "nearRT-RIC IP Address = 10.20.11.30, PORT = 36422" "RIC binds E42 on 10.20.11.30:36422"

hdr "E2 Setup Request -> Response and RAN functions"
check_contains "$riclog" "E2 SETUP-REQUEST rx from PLMN" "RIC received E2 Setup Request"
check_contains "$riclog" "Node ID 411 RAN type ngran_gNB_DU" "E2 Setup Request from gNB node 411 (ngran_gNB_DU)"
check_contains "$riclog" "Accepting RAN function ID 2 with def = ORAN-E2SM-KPM-v03.00" "RIC accepted RAN function ID 2 (KPM v3.00)"
check_contains "$riclog" "Accepting RAN function ID 3 with def = ORAN-E2SM-RC-v01.0" "RIC accepted RAN function ID 3 (RC v1.03)"
gnblog=$(docker logs p3-gnb 2>&1 || true)
check_contains "$gnblog" 'E2setupResponse' "gNB received E2 Setup Response"
check_contains "$gnblog" "E2 Setup procedure successful." "gNB reports E2 Setup procedure successful"
check_contains "$gnblog" "Added supported RAN function with id 2" "gNB registered RAN function id 2"
check_contains "$gnblog" "Added supported RAN function with id 3" "gNB registered RAN function id 3"

hdr "E2 SCTP association"
assoc=$(docker exec p3-flexric ss -Sn 2>/dev/null || true)
if grep -q 'ESTAB' <<<"$assoc" && grep -q '10.20.11.10' <<<"$assoc" && grep -q '36421' <<<"$assoc"; then
    ok "E2 SCTP association ESTAB FlexRIC 10.20.11.30:36421 <-> gNB 10.20.11.10"
else
    fail "E2 SCTP association not established (ss -Sn: $assoc)"
fi
printf '%s\n' "$assoc" | sed 's/^/# /'

hdr "verdict"
if [[ $FAILS -eq 0 ]]; then
    echo "B3 PASS"
    exit 0
else
    echo "B3 FAIL ($FAILS check(s) failed)"
    exit 1
fi
