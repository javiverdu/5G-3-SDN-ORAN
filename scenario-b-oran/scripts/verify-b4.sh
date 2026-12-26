#!/usr/bin/env bash
# =============================================================================
# B4 — OCUDU gNB gate (gnb_zmq.yaml).
#
# Checks: gNB process and config invariants (n3, ARFCN 368500, 10 MHz, SCS 15,
# PCI 1, PLMN 00101, TAC 1, ZMQ 11.52 Msps, N2/N3 binds, DU E2 + KPM + RC),
# cell up, NG Setup with the AMF, E2 Setup with FlexRIC and the N2/E2 SCTP
# associations plus the N3 GTP-U socket. Writes results/b4-gnb.txt.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/b4-gnb.txt"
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

printf '# B4 — OCUDU gNB on 10.20.11.10 (ZMQ, n3, E2 DU agent)\n# generated: %s\n# host: %s\n' \
    "$(date -Is)" "$(hostname)"

hdr "container and process"
state=$(docker inspect -f '{{.State.Running}}' p3-gnb 2>/dev/null)
if [[ "$state" == "true" ]]; then ok "p3-gnb running"; else fail "p3-gnb not running (state=${state:-missing})"; fi
proc=$(docker exec p3-gnb pgrep -a gnb 2>/dev/null || true)
check_contains "$proc" "gnb_zmq.yaml" "gnb process runs gnb_zmq.yaml"
printf '%s\n' "$proc" | sed 's/^/# /'

hdr "configuration invariants (gnb_zmq.yaml)"
cfg=$(docker exec p3-gnb cat /config/gnb_zmq.yaml 2>/dev/null || true)
check_contains "$cfg" "device_driver: zmq" "radio driver ZMQ"
check_contains "$cfg" "srate: 11.52" "sample rate 11.52 Msps"
check_contains "$cfg" "band: 3" "band n3"
check_contains "$cfg" "dl_arfcn: 368500" "DL ARFCN 368500"
check_contains "$cfg" "channel_bandwidth_MHz: 10" "channel bandwidth 10 MHz"
check_contains "$cfg" "common_scs: 15" "SCS 15 kHz"
check_contains "$cfg" "pci: 1" "PCI 1"
check_contains "$cfg" 'plmn: "00101"' "PLMN 00101"
check_contains "$cfg" "tac: 1" "TAC 1"
check_contains "$cfg" "addrs: 10.20.2.12" "AMF address 10.20.2.12"
check_contains "$cfg" "bind_addrs: 10.20.2.11" "N2 bind address 10.20.2.11"
check_contains "$cfg" "bind_addr: 10.20.3.11" "N3 GTP-U bind address 10.20.3.11"
check_contains "$cfg" "enable_du_e2: true" "DU E2 agent enabled"
check_contains "$cfg" "e2sm_kpm_enabled: true" "E2SM-KPM enabled"
check_contains "$cfg" "e2sm_rc_enabled: true" "E2SM-RC enabled"
check_contains "$cfg" "10.20.11.30" "RIC address 10.20.11.30"
check_contains "$cfg" "10.20.11.10" "E2 bind address 10.20.11.10"

hdr "cell bring-up"
log=$(docker logs p3-gnb 2>&1 | grep -E 'Cell pci=|nof_crbs|Cell scheduling was activated|Cell was activated|DU-High started successfully|F1 Setup: Procedure completed successfully|N2: Connection to AMF|NGSetupRequest|NGSetupResponse|NG Setup Procedure|E2: Connection to Near-RT-RIC|E2 Setup procedure successful|Added supported RAN function with id' | tail -60 || true)
check_contains "$log" "Cell pci=1, bw=10 MHz, 1T1R, dl_arfcn=368500 (n3)" "cell configured: PCI 1, 10 MHz, 1T1R, ARFCN 368500, n3"
check_contains "$log" "nof_crbs: 52 scs:15kHz, ssb_scs:15kHz" "52 CRBs, SCS 15 kHz, SSB SCS 15 kHz"
check_contains "$log" "cell=0: Cell scheduling was activated." "cell scheduling activated"
check_contains "$log" "cell=0: Cell was activated" "cell activated (MAC)"
check_contains "$log" "DU-High started successfully" "DU-High started"
check_contains "$log" "F1 Setup: Procedure completed successfully." "F1 Setup DU<->CU-CP completed"

hdr "NG Setup with the AMF"
check_contains "$log" "N2: Connection to AMF on 10.20.2.12:38412 was established" "N2 SCTP connection to AMF 10.20.2.12:38412"
check_contains "$log" "NGSetupRequest" "NGSetupRequest sent"
check_contains "$log" "NGSetupResponse" "NGSetupResponse received"
check_contains "$log" '"NG Setup Procedure" finished successfully' "NG Setup procedure successful"
amflog=$(docker exec p3-amf cat /open5gs/install/var/log/open5gs/amf.log 2>/dev/null || true)
check_contains "$amflog" "gNB-N2 accepted[10.20.2.11]" "AMF accepted gNB-N2 10.20.2.11"
check_contains "$amflog" "Number of gNBs is now 1" "AMF counts one gNB"

hdr "E2 Setup with FlexRIC"
check_contains "$log" "E2: Connection to Near-RT-RIC on 10.20.11.30:36421 established" "E2 SCTP connection to FlexRIC 10.20.11.30:36421"
check_contains "$log" "E2 Setup procedure successful." "E2 Setup procedure successful"
check_contains "$log" "Added supported RAN function with id 2" "RAN function id 2 (KPM) registered"
check_contains "$log" "Added supported RAN function with id 3" "RAN function id 3 (RC) registered"

hdr "sockets and SCTP associations"
# sctp_diag is not loaded on a freshly booted host, so ss -S cannot list SCTP
# sockets; /proc/net/sctp/assocs is the kernel's own association table.
sctp=$(docker exec p3-gnb cat /proc/net/sctp/assocs 2>/dev/null || true)
if grep -qE '38412.*10\.20\.2\.11.*10\.20\.2\.12' <<<"$sctp" && grep -qE '36421.*10\.20\.11\.10.*10\.20\.11\.30' <<<"$sctp"; then
    ok "gNB SCTP associations to AMF (10.20.2.12:38412) and FlexRIC (10.20.11.30:36421)"
else
    fail "gNB SCTP associations missing (/proc/net/sctp/assocs: $sctp)"
fi
printf '%s\n' "$sctp" | sed 's/^/# /'
udp=$(docker exec p3-gnb ss -lun 2>/dev/null || true)
udp_proc=$(docker exec p3-gnb cat /proc/net/udp 2>/dev/null || true)
# 10.20.3.11:2152 in /proc/net/udp hex form (little-endian address, port 0x0868)
if grep -qF '10.20.3.11:2152' <<<"$udp" || grep -qiE '^[[:space:]]*[0-9]+:[[:space:]]*0B03140A:0868[[:space:]]+[0-9A-F]+:[0-9A-F]+[[:space:]]+07[[:space:]]' <<<"$udp_proc"; then
    ok "N3 GTP-U socket bound on 10.20.3.11:2152"
else
    fail "N3 GTP-U socket bound on 10.20.3.11:2152 -> missing in ss and /proc/net/udp"
fi

hdr "verdict"
if [[ $FAILS -eq 0 ]]; then
    echo "B4 PASS"
    exit 0
else
    echo "B4 FAIL ($FAILS check(s) failed)"
    exit 1
fi
