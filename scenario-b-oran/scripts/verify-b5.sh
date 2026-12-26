#!/usr/bin/env bash
# =============================================================================
# B5 — srsUE end-to-end gate (ue_zmq.conf).
#
# Checks: srsUE process/config, radio init + cell search, RA, RRC setup, 5G
# registration, PDU session, tun_srsue inside the ue1 namespace with an address
# from 10.45.0.0/16, default route via the PDU gateway, SMF/UPF session record,
# and DN reachability in both directions with a bounded ICMP capture on the N6
# data endpoint. Writes results/b5-srsue.txt.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/b5-srsue.txt"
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

printf '# B5 — srsUE end-to-end over ZeroMQ with the OCUDU gNB\n# generated: %s\n# host: %s\n' \
    "$(date -Is)" "$(hostname)"

hdr "container and process"
state=$(docker inspect -f '{{.State.Running}}' p3-srsue 2>/dev/null)
if [[ "$state" == "true" ]]; then ok "p3-srsue running"; else fail "p3-srsue not running (state=${state:-missing})"; fi
proc=$(docker exec p3-srsue pgrep -a srsue 2>/dev/null || true)
check_contains "$proc" "srsue /config/ue_zmq.conf" "srsue process runs /config/ue_zmq.conf"
printf '%s\n' "$proc" | sed 's/^/# /'

hdr "configuration invariants (ue_zmq.conf)"
cfg=$(docker exec p3-srsue cat /config/ue_zmq.conf 2>/dev/null || true)
check_contains "$cfg" "device_name = zmq" "RF device ZeroMQ"
check_contains "$cfg" "base_srate=11.52e6" "ZMQ base sample rate 11.52 Msps"
check_contains "$cfg" "srate = 11.52e6" "RF sampling rate 11.52 Msps"
check_contains "$cfg" "bands = 3" "NR band n3"
check_contains "$cfg" "dl_nr_arfcn = 368500" "DL ARFCN 368500"
check_contains "$cfg" "ssb_nr_arfcn = 367930" "SSB ARFCN 367930"
check_contains "$cfg" "nof_prb = 52" "52 PRBs (10 MHz)"
check_contains "$cfg" "scs = 15" "SCS 15 kHz"
check_contains "$cfg" "imsi = 001011234567895" "USIM IMSI matches the provisioned subscriber"
check_contains "$cfg" "opc  = 8E27B6AF0E692E750F32667A3B14605D" "USIM OPc matches the subscriber"
check_contains "$cfg" "k    = 8baf473f2f8fd09487cccbd7097c6862" "USIM K matches the subscriber"
check_contains "$cfg" "apn = internet" "DNN/APN internet"
check_contains "$cfg" "apn_protocol = ipv4" "IPv4 session requested"
check_contains "$cfg" "netns = ue1" "TUN device requested in netns ue1"
check_contains "$cfg" "ip_devname = tun_srsue" "TUN device name tun_srsue"

hdr "radio init, RA, RRC and 5G registration (srsUE log)"
uelog=$(docker logs p3-srsue 2>&1 | grep -E 'Read Home PLMN Id=|Cell search found ARFCN=|RA completed\.|SRB0 - Rx rrcSetup|SRB1 - Tx rrcSetupComplete|Finished Connection Setup successfully|Sending Registration Request|Handling Registration Accept|Sending PDU Session Establishment Request|PDU Session Establishment successful' | tail -80 || true)
check_contains "$uelog" "Read Home PLMN Id=00101" "USIM reads home PLMN 00101"
check_contains "$uelog" "Cell search found ARFCN=0 PCI=1" "cell search finds PCI 1"
check_contains "$uelog" "RA completed." "random access completed"
check_contains "$uelog" "SRB0 - Rx rrcSetup" "RRCSetup received on SRB0"
check_contains "$uelog" "SRB1 - Tx rrcSetupComplete" "RRCSetupComplete transmitted"
check_contains "$uelog" "Finished Connection Setup successfully" "RRC connection setup successful"
check_contains "$uelog" "Sending Registration Request" "5G registration request sent"
check_contains "$uelog" "Handling Registration Accept" "5G registration accepted"
check_contains "$uelog" "Sending PDU Session Establishment Request" "PDU session establishment requested"
check_contains "$uelog" "PDU Session Establishment successful" "PDU session establishment successful"

hdr "gNB view of the UE"
gnblog=$(docker logs p3-gnb 2>&1 | grep -E 'PRACH: rsi=|RRC Setup Procedure|PDU Session Resource Setup Procedure' | tail -40 || true)
check_contains "$gnblog" "PRACH: rsi=1" "gNB detects PRACH preamble"
check_contains "$gnblog" "RRC Setup Procedure\" finished successfully" "gNB completes RRC Setup"
check_contains "$gnblog" "\"PDU Session Resource Setup Procedure\" finished successfully" "gNB completes PDU Session Resource Setup"

hdr "netns ue1 and tun_srsue"
netns=$(docker exec p3-srsue ip netns list 2>/dev/null || true)
check_contains "$netns" "ue1" "ue1 network namespace exists inside p3-srsue"
link=$(docker exec p3-srsue ip netns exec ue1 ip -o link show tun_srsue 2>/dev/null || true)
if [[ -n "$link" ]]; then ok "tun_srsue present inside netns ue1"; else fail "tun_srsue missing inside netns ue1"; fi
addr=$(docker exec p3-srsue ip netns exec ue1 ip -4 -o addr show tun_srsue 2>/dev/null || true)
UE_IP=$(awk '{print $4}' <<<"$addr" | cut -d/ -f1 | head -1)
UE_PREFIX=$(awk '{print $4}' <<<"$addr" | cut -d/ -f2 | head -1)
printf '%s\n' "$addr" | sed 's/^/# /'
if [[ "$UE_IP" =~ ^10\.45\.0\.[0-9]+$ && "$UE_PREFIX" == "16" ]]; then
    ok "tun_srsue has $UE_IP/16 (from pool 10.45.0.0/16)"
else
    fail "tun_srsue address expected 10.45.0.x/16, got '$UE_IP/$UE_PREFIX'"
fi
if [[ -n "$UE_IP" && "$UE_IP" != "10.45.0.1" && "$UE_IP" != "10.45.0.0" ]]; then
    ok "UE address $UE_IP is a valid host address in the pool"
else
    fail "UE address '$UE_IP' is not a valid pool host"
fi
routes=$(docker exec p3-srsue ip netns exec ue1 ip route 2>/dev/null || true)
printf '%s\n' "$routes" | sed 's/^/# route: /'
check_contains "$routes" "default via 10.45.0.1 dev tun_srsue" "default route via PDU gateway 10.45.0.1"
check_contains "$routes" "10.45.0.0/16 dev tun_srsue" "connected route 10.45.0.0/16 on tun_srsue"

hdr "core session record"
smflog=$(docker exec p3-smf cat /open5gs/install/var/log/open5gs/smf.log 2>/dev/null || true)
upflog=$(docker exec p3-upf cat /open5gs/install/var/log/open5gs/upf.log 2>/dev/null || true)
if [[ -n "$UE_IP" ]]; then
    check_contains "$smflog" "UE SUPI[imsi-001011234567895] DNN[internet] IPv4[$UE_IP]" "SMF records the UE session with IPv4 $UE_IP"
    check_contains "$upflog" "APN[internet] PDN-Type[1] IPv4[$UE_IP]" "UPF records the UE F-SEID with IPv4 $UE_IP"
fi

hdr "DN reachability both directions (bounded ICMP capture on p3-dn)"
if [[ -n "$UE_IP" ]]; then
    gw=$(docker exec p3-srsue ip netns exec ue1 ping -c 2 -W 1 10.45.0.1 2>&1 || true)
    if grep -q '0% packet loss' <<<"$gw"; then ok "UE reaches PDU gateway 10.45.0.1"; else fail "UE cannot reach PDU gateway 10.45.0.1"; fi
    docker exec -d p3-dn sh -c 'timeout 10 tcpdump -i eth0 -nn -l -c 8 icmp > /tmp/b5cap.txt 2>&1'
    sleep 1
    up=$(docker exec p3-srsue ip netns exec ue1 ping -c 2 -W 2 10.20.6.20 2>&1 || true)
    down=$(docker exec p3-dn ping -c 2 -W 2 "$UE_IP" 2>&1 || true)
    sleep 1
    if grep -q '0% packet loss' <<<"$up"; then ok "UE -> DN 10.20.6.20 ICMP echo, 0% loss"; else fail "UE -> DN 10.20.6.20 failed"; fi
    if grep -q '0% packet loss' <<<"$down"; then ok "DN 10.20.6.20 -> UE $UE_IP ICMP echo, 0% loss"; else fail "DN -> UE failed"; fi
    cap=$(docker exec p3-dn cat /tmp/b5cap.txt 2>/dev/null || true)
    printf '%s\n' "$cap" | sed 's/^/# cap: /'
    check_contains "$cap" "$UE_IP > 10.20.6.20: ICMP echo request" "capture: UE $UE_IP -> DN echo request"
    check_contains "$cap" "10.20.6.20 > $UE_IP: ICMP echo reply" "capture: DN -> UE echo reply"
    check_contains "$cap" "10.20.6.20 > $UE_IP: ICMP echo request" "capture: DN -> UE echo request"
    check_contains "$cap" "$UE_IP > 10.20.6.20: ICMP echo reply" "capture: UE -> DN echo reply"
    if grep -q '0 packets dropped by kernel' <<<"$cap"; then ok "bounded pcap ended without kernel drops"; else fail "bounded pcap did not report clean end"; fi
else
    fail "no UE address available for connectivity checks"
fi

hdr "verdict"
if [[ $FAILS -eq 0 ]]; then
    echo "B5 PASS"
    exit 0
else
    echo "B5 FAIL ($FAILS check(s) failed)"
    exit 1
fi
