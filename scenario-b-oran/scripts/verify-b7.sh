#!/usr/bin/env bash
# =============================================================================
# B7 — extended KPM monitoring xApp + consolidated CSV export.
#
# Starts the custom KPM xApp at 10.20.11.32 (E2SM-KPM v3, Style 1 / Action
# Format 1 / Indication Format 1, 1000 ms, ngran_gNB_DU) subscribing to the two
# base metrics plus RRU.PrbTotDl, RRU.PrbTotUl and DRB.RlcSduDelayDl in that
# order. Generates UL and DL UE traffic, stops the xApp, validates the
# consolidated CSV (header/units/order/timestamps/interval, values per metric),
# writes run metadata, copies the CSV to results/b7-kpm.csv and the summary to
# results/b7-kpm-extended.txt.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/b7-kpm-extended.txt"
RUN_ID=${B7_RUN_ID:-$(date -u +%Y%m%dT%H%M%SZ)_b7}
RUN_DIR="$HERE/runs/$RUN_ID"
mkdir -p "$ROOT/results" "$RUN_DIR"
rm -f "$RUN_DIR/kpm.csv"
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

printf '# B7 — extended KPM xApp and consolidated CSV export\n# generated: %s\n# host: %s\n# run_id: %s\n' \
    "$(date -Is)" "$(hostname)" "$RUN_ID"

hdr "preconditions (core, RAN, UE)"
for c in p3-flexric p3-gnb p3-srsue; do
    [[ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)" == "true" ]] && ok "$c running" || fail "$c not running"
done
ue_ip=$(docker exec p3-srsue ip netns exec ue1 ip -4 -o addr show tun_srsue 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
if [[ -n "$ue_ip" ]]; then ok "UE address inside netns ue1 is $ue_ip"; else fail "no UE address in netns ue1"; fi
if docker exec p3-srsue ip netns exec ue1 ping -c 1 -W 2 10.20.6.20 >/dev/null 2>&1; then
    ok "UE -> DN 10.20.6.20 reachable before B7 run"
else
    fail "UE cannot reach 10.20.6.20 before B7 run"
fi

hdr "custom KPM xApp at 10.20.11.32 (persistent subscription, per-run CSV)"
if [[ "$(docker inspect -f '{{.State.Running}}' p3-xapp-kpm-custom 2>/dev/null)" != "true" ]]; then
    if docker compose -f "$HERE/compose/docker-compose.oran.yaml" --profile xapps up -d --no-build xapp-kpm-custom >/dev/null 2>&1; then
        ok "custom KPM xApp container started"
    else
        fail "custom KPM xApp container did not start"
    fi
else
    ok "custom KPM xApp container already running (persistent subscription)"
fi
for _ in $(seq 1 60); do
    if docker logs p3-xapp-kpm-custom 2>&1 | grep -q 'XAPP_KPM_P3 subscription_success=1'; then break; fi
    sleep 0.5
done
printf '%s\n' "$RUN_ID" > "$HERE/runs/run_control.tmp"
mv -f "$HERE/runs/run_control.tmp" "$HERE/runs/run_control"
for _ in $(seq 1 60); do
    rows=$(wc -l < "$RUN_DIR/kpm.csv" 2>/dev/null || echo 0)
    if [[ "${rows:-0}" -ge 3 ]]; then break; fi
    sleep 0.5
done
rows=$(wc -l < "$RUN_DIR/kpm.csv" 2>/dev/null || echo 0)
if [[ "${rows:-0}" -ge 3 ]]; then
    ok "run $RUN_ID active: CSV=/runs/$RUN_ID/kpm.csv has $((rows - 1)) data rows"
else
    fail "custom KPM xApp did not write run $RUN_ID to /runs/$RUN_ID/kpm.csv"
fi
since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
sleep 4

ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' p3-xapp-kpm-custom 2>/dev/null | tr ' ' '\n' | grep -E '^10\.20\.11\.' || true)
if [[ "$ip" == "10.20.11.32" ]]; then ok "custom xApp address 10.20.11.32 on ran-net"; else fail "custom xApp address expected 10.20.11.32, got '${ip:-none}'"; fi
xlog=$(docker logs p3-xapp-kpm-custom 2>&1 | grep -E '^XAPP_KPM_P3' || true)
check_contains "$xlog" "XAPP_KPM_P3 metric_order[0]=DRB.UEThpDl unit=kbps" "metric order 0: DRB.UEThpDl (kbps)"
check_contains "$xlog" "XAPP_KPM_P3 metric_order[1]=DRB.UEThpUl unit=kbps" "metric order 1: DRB.UEThpUl (kbps)"
check_contains "$xlog" "XAPP_KPM_P3 metric_order[2]=RRU.PrbTotDl unit=%" "metric order 2: RRU.PrbTotDl (%)"
check_contains "$xlog" "XAPP_KPM_P3 metric_order[3]=RRU.PrbTotUl unit=%" "metric order 3: RRU.PrbTotUl (%)"
check_contains "$xlog" "XAPP_KPM_P3 metric_order[4]=DRB.RlcSduDelayDl unit=0.1ms" "metric order 4: DRB.RlcSduDelayDl (0.1 ms)"
check_contains "$xlog" "subscribe ran_func=2 style=1 action_format=1 ev_trigger_format=1 period_ms=1000" "KPM v3 Style 1 / Action Format 1 / Event Trigger Format 1, 1000 ms"
check_contains "$xlog" "XAPP_KPM_P3 subscription_success=1" "subscription accepted by the RIC"
check_contains "$xlog" "XAPP_KPM_P3 switched_run=$RUN_ID" "xApp switched CSV to run $RUN_ID"

hdr "gNB admission of the five metrics (support check)"
glog=$(docker logs p3-gnb 2>&1 | grep -E 'Admitting action|admitted actions' | tail -6 || true)
printf '%s\n' "$glog" | sed 's/^/# /'
for m in DRB.UEThpDl DRB.UEThpUl RRU.PrbTotDl RRU.PrbTotUl DRB.RlcSduDelayDl; do
    if grep -qF "$m" <<<"$glog"; then ok "gNB admitted metric $m"; else fail "gNB did not admit metric $m"; fi
done

hdr "traffic bursts (UL then DL)"
ul_start=$(date +%s%3N)
docker exec p3-srsue ip netns exec ue1 ping -s 1400 -i 0.001 -c 1500 -W 1 10.20.6.20 >/tmp/b7_ul.txt 2>&1 || true
ul_end=$(date +%s%3N)
note "uplink burst (ue1 -> 10.20.6.20, 1500 pings): $((ul_end - ul_start)) ms"
sleep 4
dl_start=$(date +%s%3N)
docker exec p3-dn ping -s 1400 -i 0.001 -c 1500 -W 1 "$ue_ip" >/tmp/b7_dl.txt 2>&1 || true
dl_end=$(date +%s%3N)
note "downlink burst (10.20.6.20 -> $ue_ip, 1500 pings): $((dl_end - dl_start)) ms"
sleep 6
# Close the KPM CSV for this run; the custom xApp keeps its E42 subscription.
printf 'idle\n' > "$HERE/runs/run_control.tmp"
mv -f "$HERE/runs/run_control.tmp" "$HERE/runs/run_control"
sleep 2
note "run closed (control=idle); custom xApp stays subscribed"

cp "$RUN_DIR/kpm.csv" "$ROOT/results/b7-kpm.csv"

cat > "$RUN_DIR/meta.json" <<EOF
{
  "run_id": "$RUN_ID",
  "phase": "B7",
  "e2sm_kpm": {"version": "v3", "style": 1, "action_format": 1, "indication_format": 1, "period_ms": 1000, "ran_type": "ngran_gNB_DU", "ran_func_id": 2},
  "metrics_order": ["DRB.UEThpDl", "DRB.UEThpUl", "RRU.PrbTotDl", "RRU.PrbTotUl", "DRB.RlcSduDelayDl"],
  "units": {"DRB.UEThpDl": "kbps", "DRB.UEThpUl": "kbps", "RRU.PrbTotDl": "%", "RRU.PrbTotUl": "%", "DRB.RlcSduDelayDl": "0.1ms"},
  "units_source": "OCUDU e2sm_kpm_metric_defs.h (3GPP TS 28.552)",
  "cell_context": {"source": "gNB gnb_zmq.yaml, not E2SM-KPM", "gnb_id": 411, "pci": 1, "plmn": "00101", "tac": 1, "dl_arfcn": 368500, "bandwidth_mhz": 10, "scs_khz": 15},
  "ue_context": {"source": "ue1 netns / SMF-UPF session record, not E2SM-KPM", "ue_ip": "$ue_ip", "ue_id_in_kpm": "unavailable (Style 1 E2-node report has no UE identifier)"},
  "traffic": {"ul": "ue1 -> 10.20.6.20 ping -s 1400 -i 0.001 -c 1500", "dl": "10.20.6.20 -> $ue_ip ping -s 1400 -i 0.001 -c 1500", "ul_start_unix_ms": $ul_start, "ul_end_unix_ms": $ul_end, "dl_start_unix_ms": $dl_start, "dl_end_unix_ms": $dl_end},
  "kpm_csv": "results/b7-kpm.csv"
}
EOF
cp "$RUN_DIR/meta.json" "$ROOT/results/b7-run-meta.json"
note "run metadata written to scenario-b-oran/runs/$RUN_ID/meta.json and results/b7-run-meta.json"

hdr "CSV validation (order, units, timestamps, interval, values)"
if /usr/bin/python3 - "$ROOT/results/b7-kpm.csv" "$RUN_ID" "$ul_start" "$ul_end" "$dl_start" "$dl_end" <<'PY'
import csv, statistics, sys
path, run_id, ul_start, ul_end, dl_start, dl_end = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5]), int(sys.argv[6])
expected_header = [
    'run_id', 'timestamp_unix_ms', 'seq', 'granularity_ms', 'names_source',
    'DRB.UEThpDl[kbps]', 'DRB.UEThpUl[kbps]', 'RRU.PrbTotDl[%]', 'RRU.PrbTotUl[%]',
    'DRB.RlcSduDelayDl[0.1ms]',
]
metrics = ['DRB.UEThpDl', 'DRB.UEThpUl', 'RRU.PrbTotDl', 'RRU.PrbTotUl', 'DRB.RlcSduDelayDl']
rows = []
with open(path, newline='') as fh:
    rd = csv.reader(fh)
    header = next(rd, None)
    if header != expected_header:
        print(f'FAIL: header mismatch: {header}')
        sys.exit(1)
    for row in rd:
        if not row:
            continue
        if len(row) != len(expected_header):
            print(f'FAIL: row has {len(row)} columns, expected {len(expected_header)}: {row}')
            sys.exit(1)
        rows.append(dict(zip(expected_header, row)))
if len(rows) < 8:
    print(f'FAIL: only {len(rows)} data rows in CSV')
    sys.exit(1)
print(f'# CSV rows: {len(rows)}; header OK (units embedded in column names)')
ns = sorted({r['names_source'] for r in rows})
print(f'# names_source: {ns}')
if ns not in (['indication'], ['subscription_order']):
    print(f'FAIL: unexpected names_source mixture {ns}')
    sys.exit(1)
ts = []
prev = None
for r in rows:
    if r['run_id'] != run_id:
        print(f'FAIL: run_id mismatch {r["run_id"]} != {run_id}')
        sys.exit(1)
    if r['granularity_ms'] != '1000':
        print(f'FAIL: granularity_ms {r["granularity_ms"]} != 1000')
        sys.exit(1)
    t = int(r['timestamp_unix_ms'])
    if prev is not None and t <= prev:
        print(f'FAIL: non-increasing timestamp {prev} -> {t}')
        sys.exit(1)
    prev = t
    ts.append(t)
dts = [b - a for a, b in zip(ts, ts[1:])]
med = statistics.median(dts)
print(f'# report interval ms: n={len(dts)} min={min(dts)} median={med} max={max(dts)}')
if not all(850 <= d <= 2100 for d in dts):
    print(f'FAIL: report interval outside 850..2100 ms: {[d for d in dts if not 850 <= d <= 2100]}')
    sys.exit(1)
if not (950 <= med <= 1350):
    print(f'FAIL: median report interval {med} ms is not ~1000 ms')
    sys.exit(1)

def num(v):
    if v == 'unavailable':
        return None
    try:
        return float(v)
    except ValueError:
        return None

def window(t0, t1):
    return [r for r in rows if t0 <= int(r['timestamp_unix_ms']) <= t1]

base = window(ts[0], ul_start - 200)
ulw = window(ul_start, ul_end + 1000)
dlw = window(dl_start, dl_end + 1000)
for label, win in (('baseline', base), ('ul', ulw), ('dl', dlw)):
    print(f'# {label} rows: {len(win)}')
if not ulw or not dlw:
    print('FAIL: no CSV rows sampled inside traffic windows')
    sys.exit(1)
summary = {}
for m in metrics:
    col = f'{m}[%s]' % {'DRB.UEThpDl': 'kbps', 'DRB.UEThpUl': 'kbps', 'RRU.PrbTotDl': '%', 'RRU.PrbTotUl': '%', 'DRB.RlcSduDelayDl': '0.1ms'}[m]
    allv = [num(r[col]) for r in rows]
    numeric = [v for v in allv if v is not None]
    if not numeric:
        print(f'FAIL: metric {m} never populated numerically (all unavailable)')
        sys.exit(1)
    idle = [num(r[col]) for r in base if num(r[col]) is not None]
    ulv = [num(r[col]) for r in ulw if num(r[col]) is not None]
    dlv = [num(r[col]) for r in dlw if num(r[col]) is not None]
    peak = max(numeric)
    summary[m] = (len(numeric), min(numeric), peak, statistics.mean(numeric), max(idle or [0.0]), max(ulv or [0.0]), max(dlv or [0.0]))
    print(f'# {m}: numeric_rows={len(numeric)} min={min(numeric):.3f} max={peak:.3f} mean={statistics.mean(numeric):.3f} idle_max={max(idle or [0.0]):.3f} ul_max={max(ulv or [0.0]):.3f} dl_max={max(dlv or [0.0]):.3f}')
    if not ulv or not dlv:
        print(f'FAIL: metric {m} has unavailable values in a traffic window')
        sys.exit(1)
# traffic reaction per metric family
if max(v for v in [num(r['DRB.UEThpDl[kbps]']) for r in dlw] if v is not None) < 300:
    print('FAIL: DRB.UEThpDl did not react in DL window')
    sys.exit(1)
if max(v for v in [num(r['DRB.UEThpUl[kbps]']) for r in ulw] if v is not None) < 300:
    print('FAIL: DRB.UEThpUl did not react in UL window')
    sys.exit(1)
prb_dl = [num(r['RRU.PrbTotDl[%]']) for r in rows if num(r['RRU.PrbTotDl[%]']) is not None]
prb_ul = [num(r['RRU.PrbTotUl[%]']) for r in rows if num(r['RRU.PrbTotUl[%]']) is not None]
if max(prb_dl) <= 0 or max(prb_ul) <= 0:
    print(f'FAIL: PRB utilisation did not react (dl max={max(prb_dl)}, ul max={max(prb_ul)})')
    sys.exit(1)
delay = [num(r['DRB.RlcSduDelayDl[0.1ms]']) for r in rows if num(r['DRB.RlcSduDelayDl[0.1ms]']) is not None]
if max(delay) <= 0 or min(delay) < 0:
    print(f'FAIL: DRB.RlcSduDelayDl values not populated (>0) in 0.1 ms units: min={min(delay)} max={max(delay)}')
    sys.exit(1)
print('RESULT: CSV structure, order, units, cadence and all five metrics validated')
PY
then ok "B7 CSV validated: five metrics populated with documented units/order"
else fail "B7 CSV validation failed (see parser output above)"
fi

hdr "CSV excerpt"
head -3 "$ROOT/results/b7-kpm.csv" | sed 's/^/# /'
tail -3 "$ROOT/results/b7-kpm.csv" | sed 's/^/# /'

hdr "verdict"
if [[ $FAILS -eq 0 ]]; then
    echo "B7 PASS"
    exit 0
else
    echo "B7 FAIL ($FAILS check(s) failed)"
    exit 1
fi
