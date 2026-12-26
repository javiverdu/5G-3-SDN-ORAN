#!/usr/bin/env bash
# =============================================================================
# B6 — initial KPM monitoring xApp gate (E2SM-KPM v3, Style 1 / Format 1).
#
# Verifies the KPM xApp container (10.20.11.31, E42 -> 10.20.11.30:36422) is a
# fresh subscription with period 1000 ms, metrics DRB.UEThpDl and
# DRB.UEThpUl, receives Indication Message Format 1 indications at ~1 s
# intervals, and that the reported values react to controlled UE traffic
# (uplink burst from ue1, downlink burst from the N6 endpoint). Evidence in
# results/b6-kpm.txt.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/b6-kpm.txt"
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

printf '# B6 — KPM monitoring xApp (E2SM-KPM v3, Style 1 / Format 1)\n# generated: %s\n# host: %s\n' \
    "$(date -Is)" "$(hostname)"

hdr "container, process and E42 target"
state=$(docker inspect -f '{{.State.Running}}' p3-xapp-kpm 2>/dev/null)
if [[ "$state" == "true" ]]; then ok "p3-xapp-kpm running"; else fail "p3-xapp-kpm not running (state=${state:-missing})"; fi
ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' p3-xapp-kpm 2>/dev/null | tr ' ' '\n' | grep -E '^10\.20\.11\.' || true)
if [[ "$ip" == "10.20.11.31" ]]; then ok "xApp container address 10.20.11.31 on ran-net"; else fail "xApp container address expected 10.20.11.31, got '${ip:-none}'"; fi
proc=$(docker exec p3-xapp-kpm pgrep -a xapp_kpm_p3 2>/dev/null || true)
check_contains "$proc" "xapp_kpm_p3" "xapp_kpm_p3 process running"
printf '%s\n' "$proc" | sed 's/^/# /'
cfg=$(docker exec p3-xapp-kpm cat /etc/flexric/flexric.conf 2>/dev/null || true)
check_contains "$cfg" "NEAR_RIC_IP = 10.20.11.30" "xApp config points at the Near-RT RIC 10.20.11.30 (E42 36422)"

hdr "live xApp subscription log"
headlog=$(docker logs p3-xapp-kpm 2>&1 | grep -E '^XAPP_KPM_P3' || true)
printf '%s\n' "$headlog" | head -15 | sed 's/^/# /'
since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
for _ in $(seq 1 120); do
    n=$(docker logs --since "$since" p3-xapp-kpm 2>&1 | grep -c '^KPM_IND' || true)
    if [[ "${n:-0}" -ge 3 ]]; then break; fi
    sleep 0.5
done
since2=$(date -u +%Y-%m-%dT%H:%M:%SZ)
sleep 4

ue_ip=$(docker exec p3-srsue ip netns exec ue1 ip -4 -o addr show tun_srsue 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
if [[ -n "$ue_ip" ]]; then ok "UE address inside netns ue1 is $ue_ip"; else fail "no UE address in netns ue1"; fi

hdr "subscription (E42, KPM v3, Style 1 / Format 1, ngran_gNB_DU)"
check_contains "$headlog" "XAPP_KPM_P3 metric_order[0]=DRB.UEThpDl unit=kbps" "metric 0 is DRB.UEThpDl (kbps)"
check_contains "$headlog" "XAPP_KPM_P3 metric_order[1]=DRB.UEThpUl unit=kbps" "metric 1 is DRB.UEThpUl (kbps)"
check_contains "$headlog" "XAPP_KPM_P3 connected_e2_nodes=1" "xApp connects to the Near-RT RIC and discovers 1 E2 node"
check_contains "$headlog" "node[0] type=7" "E2 node type is ngran_gNB_DU (FlexRIC ngran_node_t 7)"
check_contains "$headlog" "ran_func_id=2" "E2 node advertises KPM RAN function id 2"
check_contains "$headlog" "subscribe ran_func=2 style=1 action_format=1 ev_trigger_format=1 period_ms=1000" "KPM subscription: Style 1, Action Format 1, Event Trigger Format 1, 1000 ms"
check_contains "$headlog" "XAPP_KPM_P3 subscription_success=1" "KPM subscription accepted"

hdr "traffic bursts (control on the UE radio path)"
ul_start=$(date +%s%3N)
docker exec p3-srsue ip netns exec ue1 ping -s 1400 -i 0.002 -c 1000 -W 1 10.20.6.20 >/tmp/b6_ul.txt 2>&1 || true
ul_end=$(date +%s%3N)
note "uplink burst (ue1 -> 10.20.6.20, ping -s 1400 -i 0.002 -c 1000): $((ul_end - ul_start)) ms"
sleep 4
dl_start=$(date +%s%3N)
docker exec p3-dn ping -s 1400 -i 0.002 -c 1000 -W 1 "$ue_ip" >/tmp/b6_dl.txt 2>&1 || true
dl_end=$(date +%s%3N)
note "downlink burst (10.20.6.20 -> $ue_ip, ping -s 1400 -i 0.002 -c 1000): $((dl_end - dl_start)) ms"
sleep 5

log2=$(docker logs --since "$since2" p3-xapp-kpm 2>&1 || true)
printf '%s\n' "$log2" > /tmp/b6_xapp_log.txt
note "xApp log lines captured for the indication window: $(wc -l < /tmp/b6_xapp_log.txt)"

hdr "indication cadence and traffic response (parsed from KPM_IND records)"
if /usr/bin/python3 - "$ul_start" "$ul_end" "$dl_start" "$dl_end" <<'PY'
import re, sys, statistics
ul_start, ul_end, dl_start, dl_end = map(int, sys.argv[1:5])
pat = re.compile(r'^KPM_IND\s+(.*)$')
ind = {}
name_sources = set()
units = {}
order = {}
for line in open('/tmp/b6_xapp_log.txt', errors='replace'):
    m = pat.match(line.strip())
    if not m:
        continue
    kv = {}
    for tok in m.group(1).split():
        if '=' in tok:
            k, v = tok.split('=', 1)
            kv[k] = v
    if 'seq' not in kv or 'metric' not in kv:
        continue
    seq = int(kv['seq'])
    rec = ind.setdefault(seq, {'ts': int(kv['ts_unix_ms']), 'metrics': {}, 'gran': kv.get('gran_ms'), 'ns': kv.get('name_source')})
    if kv.get('value') == 'no_value':
        rec['metrics'][kv['metric']] = None
    else:
        try:
            rec['metrics'][kv['metric']] = float(kv['value'])
        except ValueError:
            rec['metrics'][kv['metric']] = None
    units[kv['metric']] = kv.get('unit')
    name_sources.add(kv.get('name_source'))
    if kv.get('name_source') == 'subscription_order':
        order[kv['metric']] = True
seqs = sorted(ind)
print(f'# parsed indications: {len(seqs)}')
if len(seqs) < 5:
    print('FAIL: fewer than 5 KPM indications received')
    sys.exit(1)
ts = [ind[s]['ts'] for s in seqs]
dts = [b - a for a, b in zip(ts, ts[1:])]
med = statistics.median(dts)
print(f'# report interval ms: n={len(dts)} min={min(dts)} median={med} max={max(dts)}')
print(f'# intervals_ms: {dts}')
print(f'# name_source values observed: {sorted(name_sources)}')
print(f'# units observed: {units}')
if sorted(name_sources) not in (['indication'], ['subscription_order']):
    print(f'FAIL: unexpected name_source mixture {sorted(name_sources)}')
    sys.exit(1)
if not all(850 <= d <= 2100 for d in dts):
    bad = [d for d in dts if not (850 <= d <= 2100)]
    print(f'FAIL: report interval outside 850..2100 ms: {bad}')
    sys.exit(1)
if not (950 <= med <= 1350):
    print(f'FAIL: median report interval {med} ms is not ~1000 ms (nominal 1000 ms, delivery jitter observed)')
    sys.exit(1)
if units.get('DRB.UEThpDl') != 'kbps' or units.get('DRB.UEThpUl') != 'kbps':
    print(f'FAIL: unexpected units {units}')
    sys.exit(1)
for s in seqs:
    missing = {'DRB.UEThpDl', 'DRB.UEThpUl'} - set(ind[s]['metrics'])
    if missing:
        print(f'FAIL: indication seq {s} missing {sorted(missing)}')
        sys.exit(1)
    if ind[s]['gran'] != '1000':
        print(f'FAIL: indication seq {s} granularity_ms={ind[s]["gran"]}')
        sys.exit(1)

def window(t0, t1):
    out = []
    for s in seqs:
        if t0 <= ind[s]['ts'] <= t1:
            out.append((s, ind[s]['ts'], ind[s]['metrics']['DRB.UEThpDl'], ind[s]['metrics']['DRB.UEThpUl']))
    return out

base = window(ts[0], ul_start - 200)
ulw = window(ul_start, ul_end + 1000)
dlw = window(dl_start, dl_end + 1000)
tail = window(dl_end + 3000, ts[-1] + 1)

def vals(rows, idx):
    return [r[idx] for r in rows if r[idx] is not None]
print(f'# baseline indications: {len(base)} DL={vals(base,2)} UL={vals(base,3)}')
print(f'# uplink-window indications: {len(ulw)} DL={vals(ulw,2)} UL={vals(ulw,3)}')
print(f'# downlink-window indications: {len(dlw)} DL={vals(dlw,2)} UL={vals(dlw,3)}')
print(f'# post-burst tail indications: {len(tail)} DL={vals(tail,2)} UL={vals(tail,3)}')
if not ulw or not dlw:
    print('FAIL: no indications sampled inside traffic windows')
    sys.exit(1)
base_ul = max(vals(base, 3) or [0.0])
base_dl = max(vals(base, 2) or [0.0])
ul_peak = max(vals(ulw, 3) or [0.0])
dl_peak = max(vals(dlw, 2) or [0.0])
print(f'# peaks: UL baseline={base_ul:.1f} kbps -> burst={ul_peak:.1f} kbps; DL baseline={base_dl:.1f} kbps -> burst={dl_peak:.1f} kbps')
if ul_peak < base_ul + 300 or ul_peak < 300:
    print(f'FAIL: DRB.UEThpUl did not react to uplink traffic (baseline {base_ul}, peak {ul_peak})')
    sys.exit(1)
if dl_peak < base_dl + 300 or dl_peak < 300:
    print(f'FAIL: DRB.UEThpDl did not react to downlink traffic (baseline {base_dl}, peak {dl_peak})')
    sys.exit(1)
print('RESULT: cadence and traffic reaction OK')
PY
then ok "indications arrive at ~1000 ms and DRB.UEThpDl/Ul react to UE traffic"
else fail "indication cadence/traffic reaction check failed (see parser output above)"
fi

hdr "excerpt of indication lines"
printf '%s\n' "$log2" | grep '^KPM_IND' | tail -8 | sed 's/^/# /'

hdr "verdict"
if [[ $FAILS -eq 0 ]]; then
    echo "B6 PASS"
    exit 0
else
    echo "B6 FAIL ($FAILS check(s) failed)"
    exit 1
fi
