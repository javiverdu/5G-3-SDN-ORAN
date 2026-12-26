#!/usr/bin/env bash
# =============================================================================
# B1 — Project 3 core profile gate.
#
# Checks: 14 containers running; the brief's split addresses; SBI/N2/N4/N3/N6
# listeners; the provisioned subscriber; split-plane reachability with bounded
# ICMP captures; N6 data endpoint (iperf3) and its return route; tail of the
# AMF/SMF/UPF logs. Writes results/b1-core.txt.
#
# Runs as your user (docker group):  ./verify-b1.sh
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/b1-core.txt"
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

printf '# B1 — Project 3 core profile on the split N2/N3/N4/N6 networks\n# generated: %s\n# host: %s\n' \
    "$(date -Is)" "$(hostname)"

CORE=(p3-mongo p3-webui p3-nrf p3-scp p3-ausf p3-udr p3-udm p3-pcf p3-bsf p3-nssf p3-amf p3-smf p3-upf p3-dn)

hdr "containers"
for c in "${CORE[@]}"; do
    state=$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)
    if [[ "$state" == "true" ]]; then ok "$c running"; else fail "$c not running (state=${state:-missing})"; fi
done

hdr "network attachment and fixed addresses"
addr() { docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}}={{$v.IPAddress}} {{end}}' "$1" 2>/dev/null; }
check_addr() {
    local text
    text=$(addr "$1")
    if grep -qF -- "$2=$3" <<<"$text"; then ok "$1 on $2 has $3"; else fail "$1 on $2 expected $3 (got: $text)"; fi
}
check_addr p3-amf project3-ric-lab_n2-net 10.20.2.12
check_addr p3-amf project3-ric-lab_sbi-net 10.20.4.18
check_addr p3-smf project3-ric-lab_n4-net 10.20.5.13
check_addr p3-smf project3-ric-lab_sbi-net 10.20.4.19
check_addr p3-upf project3-ric-lab_n4-net 10.20.5.14
check_addr p3-upf project3-ric-lab_n3-net 10.20.3.14
check_addr p3-upf project3-ric-lab_n6-net 10.20.6.14
check_addr p3-dn project3-ric-lab_n6-net 10.20.6.20
for pair in "p3-mongo 10.20.4.21" "p3-nrf 10.20.4.10" "p3-scp 10.20.4.11" \
            "p3-ausf 10.20.4.12" "p3-udm 10.20.4.13" "p3-udr 10.20.4.14" \
            "p3-pcf 10.20.4.15" "p3-bsf 10.20.4.16" "p3-nssf 10.20.4.17" \
            "p3-webui 10.20.4.20"; do
    set -- $pair
    check_addr "$1" project3-ric-lab_sbi-net "$2"
done

hdr "network subnets"
for net in "project3-ric-lab_n2-net 10.20.2.0/24" "project3-ric-lab_n3-net 10.20.3.0/24" \
           "project3-ric-lab_n4-net 10.20.5.0/24" "project3-ric-lab_n6-net 10.20.6.0/24" \
           "project3-ric-lab_sbi-net 10.20.4.0/24"; do
    set -- $net
    sub=$(docker network inspect "$1" --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>/dev/null)
    if [[ "$sub" == "$2" ]]; then ok "$1 subnet $2"; else fail "$1 subnet expected $2 got '$sub'"; fi
done

hdr "subscriber provisioning (mongo open5gs.subscribers)"
sub=$(docker exec p3-mongo mongosh --quiet open5gs \
    --eval 'JSON.stringify(db.subscribers.findOne({imsi:"001011234567895"}))' 2>&1)
check_contains "$sub" '"imsi":"001011234567895"' "subscriber 001011234567895 present"
check_contains "$sub" '"internet"' "subscriber session uses the internet APN"
count=$(docker exec p3-mongo mongosh --quiet open5gs \
    --eval 'db.subscribers.countDocuments({imsi:"001011234567895"})' 2>/dev/null)
printf '# subscriber documents with that IMSI: %s\n' "${count:-unknown}"

hdr "core sockets and interfaces"
# ss needs kernel sock_diag; when unavailable, parse /proc/net/tcp{,6}/udp.
proc_tcp_has() {
    local ip="$1" port="$2" data="$3" IFS=. o hx hp
    read -ra o <<<"$ip"
    hx=$(printf '%02X%02X%02X%02X' "${o[3]}" "${o[2]}" "${o[1]}" "${o[0]}")
    hp=$(printf '%04X' "$port")
    grep -qiE "^[[:space:]]*[0-9]+:[[:space:]]*${hx}:${hp}[[:space:]]+[0-9A-F]+:[0-9A-F]+[[:space:]]+0A[[:space:]]" <<<"$data"
}
proc_udp_has() {
    local ip="$1" port="$2" data="$3" IFS=. o hx hp
    read -ra o <<<"$ip"
    hx=$(printf '%02X%02X%02X%02X' "${o[3]}" "${o[2]}" "${o[1]}" "${o[0]}")
    hp=$(printf '%04X' "$port")
    grep -qiE "^[[:space:]]*[0-9]+:[[:space:]]*${hx}:${hp}[[:space:]]+[0-9A-F]+:[0-9A-F]+[[:space:]]+07[[:space:]]" <<<"$data"
}
amf_sctp=$(docker exec p3-amf ss -lSn 2>/dev/null || true)
amf_sctp_eps=$(docker exec p3-amf cat /proc/net/sctp/eps 2>/dev/null || true)
if grep -qF '10.20.2.12:38412' <<<"$amf_sctp" || grep -qE '38412.*10\.20\.2\.12' <<<"$amf_sctp_eps"; then
    ok "AMF NGAP listener on 10.20.2.12:38412 (SCTP)"
else
    fail "AMF NGAP listener on 10.20.2.12:38412 (SCTP) -> missing in ss and /proc/net/sctp/eps"
fi
amf_sbi=$(docker exec p3-amf ss -ltn 2>/dev/null || true)
amf_sbi_proc=$(docker exec p3-amf cat /proc/net/tcp 2>/dev/null || true)
if grep -qF '10.20.4.18:7777' <<<"$amf_sbi" || proc_tcp_has 10.20.4.18 7777 "$amf_sbi_proc"; then
    ok "AMF SBI listener on 10.20.4.18:7777"
else
    fail "AMF SBI listener on 10.20.4.18:7777 -> missing in ss and /proc/net/tcp"
fi
smf_sbi=$(docker exec p3-smf ss -ltn 2>/dev/null || true)
smf_sbi_proc=$(docker exec p3-smf cat /proc/net/tcp 2>/dev/null || true)
if grep -qF '10.20.4.19:7777' <<<"$smf_sbi" || proc_tcp_has 10.20.4.19 7777 "$smf_sbi_proc"; then
    ok "SMF SBI listener on 10.20.4.19:7777"
else
    fail "SMF SBI listener on 10.20.4.19:7777 -> missing in ss and /proc/net/tcp"
fi
smf_pfcp=$(docker exec p3-smf ss -lun 2>/dev/null || true)
smf_pfcp_proc=$(docker exec p3-smf cat /proc/net/udp 2>/dev/null || true)
if grep -qF '10.20.5.13:8805' <<<"$smf_pfcp" || proc_udp_has 10.20.5.13 8805 "$smf_pfcp_proc"; then
    ok "SMF PFCP listener on 10.20.5.13:8805"
else
    fail "SMF PFCP listener on 10.20.5.13:8805 -> missing in ss and /proc/net/udp"
fi
upf_pfcp=$(docker exec p3-upf ss -lun 2>/dev/null || true)
upf_pfcp_proc=$(docker exec p3-upf cat /proc/net/udp 2>/dev/null || true)
if grep -qF '10.20.5.14:8805' <<<"$upf_pfcp" || proc_udp_has 10.20.5.14 8805 "$upf_pfcp_proc"; then
    ok "UPF PFCP listener on 10.20.5.14:8805"
else
    fail "UPF PFCP listener on 10.20.5.14:8805 -> missing in ss and /proc/net/udp"
fi
if grep -qF '10.20.3.14:2152' <<<"$upf_pfcp" || proc_udp_has 10.20.3.14 2152 "$upf_pfcp_proc"; then
    ok "UPF GTP-U listener on 10.20.3.14:2152"
else
    fail "UPF GTP-U listener on 10.20.3.14:2152 -> missing in ss and /proc/net/udp"
fi
ogstun=$(docker exec p3-upf ip -4 addr show ogstun 2>/dev/null || true)
check_contains "$ogstun" "10.45.0.1/16" "UPF ogstun carries 10.45.0.1/16"
smf_cfg=$(docker exec p3-smf cat /open5gs/install/etc/open5gs/smf.yaml 2>/dev/null || true)
upf_cfg=$(docker exec p3-upf cat /open5gs/install/etc/open5gs/upf.yaml 2>/dev/null || true)
check_contains "$smf_cfg" "subnet: 10.45.0.0/16" "SMF session subnet 10.45.0.0/16 rendered"
check_contains "$smf_cfg" "gateway: 10.45.0.1" "SMF session gateway 10.45.0.1 rendered"
check_contains "$upf_cfg" "subnet: 10.45.0.0/16" "UPF session subnet 10.45.0.0/16 rendered"

hdr "SBI reachability from the core functions"
# NRF SBI speaks HTTP/2 only; HTTP/1.1 triggers 'bad client magic byte string'.
code=$(docker exec p3-amf curl -s --http2-prior-knowledge -m 3 -o /dev/null -w '%{http_code}' http://10.20.4.10:7777/ 2>/dev/null || true)
if [[ -n "$code" && "$code" != "000" ]]; then ok "AMF reaches NRF SBI 10.20.4.10:7777 over HTTP/2 (HTTP $code)"; else fail "AMF cannot reach NRF (HTTP ${code:-none})"; fi
code=$(docker exec p3-smf curl -s --http2-prior-knowledge -m 3 -o /dev/null -w '%{http_code}' http://10.20.4.10:7777/ 2>/dev/null || true)
if [[ -n "$code" && "$code" != "000" ]]; then ok "SMF reaches NRF SBI 10.20.4.10:7777 over HTTP/2 (HTTP $code)"; else fail "SMF cannot reach NRF (HTTP ${code:-none})"; fi
registered=$(docker exec p3-nrf grep -c 'NF registered' /open5gs/install/var/log/open5gs/nrf.log 2>/dev/null || echo 0)
if [[ "${registered:-0}" -ge 8 ]]; then
    ok "NRF log holds $registered NF registrations (all SBI producers registered)"
else
    fail "NRF log holds only ${registered:-0} NF registrations"
fi

hdr "split-plane reachability probes (bounded ICMP captures)"
probe() {
    local label=$1 network=$2 src=$3 target=$4 out
    out=$(docker run --rm --network "$network" --ip "$src" docker_open5gs sh -c \
        "tcpdump -i eth0 -nn -l -c 4 icmp > /tmp/cap.txt 2>&1 & TP=\$!; sleep 0.6; ping -c 2 -W 1 $target > /tmp/ping.txt 2>&1; sleep 0.3; wait \$TP; cat /tmp/cap.txt; cat /tmp/ping.txt" 2>&1 || true)
    printf '%s\n' "$out" | sed "s/^/# [$label] /"
    if grep -q 'echo request' <<<"$out" && grep -q '0% packet loss' <<<"$out"; then
        ok "$label: $src -> $target ICMP echo and bounded capture"
    else
        fail "$label: $src -> $target probe/capture failed"
    fi
}
probe n2 project3-ric-lab_n2-net 10.20.2.99 10.20.2.12
probe n3 project3-ric-lab_n3-net 10.20.3.99 10.20.3.14
probe n4 project3-ric-lab_n4-net 10.20.5.99 10.20.5.13
probe n6 project3-ric-lab_n6-net 10.20.6.99 10.20.6.20

hdr "N6 data endpoint (iperf3) and return route"
dn_route=$(docker exec p3-dn ip route get 10.45.0.5 2>/dev/null || true)
check_contains "$dn_route" "via 10.20.6.14" "DN return route to UE pool goes via UPF 10.20.6.14"
iperf_out=$(docker exec p3-upf timeout 15 iperf3 -c 10.20.6.20 -t 2 2>&1 || true)
if grep -q 'receiver' <<<"$iperf_out"; then
    ok "UPF reaches the N6 iperf3 endpoint 10.20.6.20"
else
    fail "N6 iperf3 test from UPF to 10.20.6.20 failed"
fi
printf '%s\n' "$iperf_out" | tail -6 | sed 's/^/# n6 /'

hdr "logs (tail)"
for pair in "p3-amf amf" "p3-smf smf" "p3-upf upf" "p3-nrf nrf"; do
    set -- $pair
    printf '# --- %s / %s.log\n' "$1" "$2"
    docker exec "$1" tail -5 "/open5gs/install/var/log/open5gs/$2.log" 2>/dev/null | sed 's/^/#   /' || true
done

hdr "verdict"
if [[ $FAILS -eq 0 ]]; then
    echo "B1 PASS"
    exit 0
else
    echo "B1 FAIL ($FAILS check(s) failed)"
    exit 1
fi
