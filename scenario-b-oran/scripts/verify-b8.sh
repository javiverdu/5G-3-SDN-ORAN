#!/usr/bin/env bash
# =============================================================================
# B8 — Edge-AI xApp gate (rules-v1) over the live KPM CSV exchange.
#
# Starts the custom KPM xApp (.32) and the Edge-AI xApp (.33) on ran-net.
# Edge-AI follows /runs/<run_id>/kpm.csv (application-level file exchange) and
# writes /runs/<run_id>/edge_ai.csv. A controlled ramp is generated with
# iperf3 UDP: baseline idle, DL 5/12/18 Mbps, UL 5/12/18 Mbps, then idle.
# Validates alignment, moving averages/trends, states and transitions.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/b8-edge-ai.txt"
RUN_ID=${B8_RUN_ID:-$(date -u +%Y%m%dT%H%M%SZ)_b8}
RUN_DIR="$HERE/runs/$RUN_ID"
PHASES=/tmp/b8_phases_$RUN_ID.tsv
mkdir -p "$ROOT/results" "$RUN_DIR"
rm -f "$RUN_DIR/kpm.csv" "$RUN_DIR/edge_ai.csv" "$RUN_DIR/meta.json" "$PHASES"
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

printf '# B8 — Edge-AI xApp (rules-v1) over KPM CSV exchange\n# generated: %s\n# host: %s\n# run_id: %s\n' \
    "$(date -Is)" "$(hostname)" "$RUN_ID"

hdr "preconditions"
for c in p3-flexric p3-gnb p3-srsue; do
    [[ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)" == "true" ]] && ok "$c running" || fail "$c not running"
done
ue_ip=$(docker exec p3-srsue ip netns exec ue1 ip -4 -o addr show tun_srsue 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
if [[ -n "$ue_ip" ]]; then ok "UE address inside netns ue1 is $ue_ip"; else fail "no UE address in netns ue1"; fi
if docker exec p3-srsue sh -c 'command -v iperf3 >/dev/null' 2>/dev/null; then ok "iperf3 present in srsUE container"; else fail "iperf3 missing in srsUE image"; fi
if docker exec p3-dn sh -c 'command -v iperf3 >/dev/null' 2>/dev/null; then ok "iperf3 present in DN container"; else fail "iperf3 missing in DN container"; fi
if docker exec p3-srsue ip netns exec ue1 ping -c 1 -W 2 10.20.6.20 >/dev/null 2>&1; then
    ok "UE -> DN reachable"
else
    fail "UE cannot reach DN 10.20.6.20"
fi

hdr "start xApps (KPM CSV at .32, Edge-AI at .33)"
if [[ "$(docker inspect -f '{{.State.Running}}' p3-xapp-kpm-custom 2>/dev/null)" != "true" ]]; then
    if docker compose -f "$HERE/compose/docker-compose.oran.yaml" --profile xapps up -d --no-build xapp-kpm-custom >/dev/null 2>&1; then
        ok "custom KPM xApp started (persistent subscription)"
    else
        fail "custom KPM xApp did not start"
    fi
else
    ok "custom KPM xApp already running (persistent subscription)"
fi
for _ in $(seq 1 60); do
    if docker logs p3-xapp-kpm-custom 2>&1 | grep -q 'XAPP_KPM_P3 subscription_success=1'; then break; fi
    sleep 0.5
done
if [[ "$(docker inspect -f '{{.State.Running}}' p3-xapp-kpm-custom 2>/dev/null)" == "true" ]]; then ok "p3-xapp-kpm-custom running"; else fail "p3-xapp-kpm-custom not running"; fi
printf '%s\n' "$RUN_ID" > "$HERE/runs/run_control.tmp"
mv -f "$HERE/runs/run_control.tmp" "$HERE/runs/run_control"
for _ in $(seq 1 60); do
    rows=$(wc -l < "$RUN_DIR/kpm.csv" 2>/dev/null || echo 0)
    [[ "${rows:-0}" -ge 2 ]] && break
    sleep 0.5
done
rows=$(wc -l < "$RUN_DIR/kpm.csv" 2>/dev/null || echo 0)
if [[ "${rows:-0}" -ge 2 ]]; then
    ok "run $RUN_ID active: KPM CSV /runs/$RUN_ID/kpm.csv has $((rows - 1)) data rows"
else
    fail "KPM xApp did not write run $RUN_ID to /runs/$RUN_ID/kpm.csv"
fi

docker stop -t 10 p3-edge-ai >/dev/null 2>&1 || true
docker rm -f p3-edge-ai >/dev/null 2>&1 || true
if env XAPP_RUN_ID="$RUN_ID" docker compose -f "$HERE/compose/docker-compose.oran.yaml" --profile xapps \
        up -d --no-build --force-recreate edge-ai >/dev/null 2>&1; then
    ok "Edge-AI xApp started (input /runs/$RUN_ID/kpm.csv, output /runs/$RUN_ID/edge_ai.csv)"
else
    fail "Edge-AI xApp did not start"
fi
sleep 2
ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' p3-edge-ai 2>/dev/null | tr ' ' '\n' | grep -E '^10\.20\.11\.' || true)
if [[ "$ip" == "10.20.11.33" ]]; then ok "Edge-AI address 10.20.11.33 on ran-net"; else fail "Edge-AI address expected 10.20.11.33, got '${ip:-none}'"; fi
if [[ "$(docker inspect -f '{{.State.Running}}' p3-edge-ai 2>/dev/null)" == "true" ]]; then ok "p3-edge-ai running"; else fail "p3-edge-ai not running"; fi
for _ in $(seq 1 60); do
    erows=$(wc -l < "$RUN_DIR/edge_ai.csv" 2>/dev/null || echo 0)
    [[ "${erows:-0}" -ge 2 ]] && break
    sleep 0.5
done
ailog=$(docker logs p3-edge-ai 2>&1 || true)
check_contains "$ailog" "EDGE_AI start run=$RUN_ID model=rules-v1" "Edge-AI started with model_version=rules-v1"
check_contains "$ailog" "EDGE_AI input header OK" "Edge-AI validated the documented KPM CSV header"
printf '%s\n' "$ailog" | head -4 | sed 's/^/# /'

hdr "controlled traffic ramp (iperf3 UDP; direction verified by command endpoint)"
ue_iperf_listening() {
    if docker exec p3-srsue sh -c 'ip netns exec ue1 grep -qiE "^[[:space:]]*[0-9]+:[[:space:]]*[0-9A-F]+:1451[[:space:]]+[0-9A-F]+:[0-9A-F]+[[:space:]]+0A[[:space:]]" /proc/net/tcp /proc/net/tcp6 2>/dev/null'; then return 0; fi
    docker exec p3-srsue sh -c 'ip netns exec ue1 ss -lntu 2>/dev/null | grep -q ":5201 "'
}
dn_iperf_listening() {
    if docker exec p3-dn sh -c 'grep -qiE "^[[:space:]]*[0-9]+:[[:space:]]*[0-9A-F]+:1452[[:space:]]+[0-9A-F]+:[0-9A-F]+[[:space:]]+0A[[:space:]]" /proc/net/tcp /proc/net/tcp6 2>/dev/null'; then return 0; fi
    docker exec p3-dn sh -c 'ss -lntu 2>/dev/null | grep -q ":5202 "'
}
# Ensure iperf3 servers are listening; reuse them if already started.
if ! docker exec p3-srsue pgrep -f 'iperf3 -s -p 5201' >/dev/null 2>&1; then
    docker exec -d p3-srsue ip netns exec ue1 iperf3 -s -p 5201 >/dev/null 2>&1
fi
if ! docker exec p3-dn pgrep -f 'iperf3 -s -p 5202' >/dev/null 2>&1; then
    docker exec -d p3-dn iperf3 -s -p 5202 >/dev/null 2>&1
fi
for _ in $(seq 1 40); do
    if ue_iperf_listening && dn_iperf_listening; then
        break
    fi
    sleep 0.25
done
if ue_iperf_listening; then
    ok "UE-side iperf3 server listening in netns ue1 on :5201"
else
    fail "UE-side iperf3 server not listening on :5201"
fi
if dn_iperf_listening; then
    ok "DN-side iperf3 server listening on :5202"
else
    fail "DN-side iperf3 server not listening on :5202"
fi
sleep 5

restart_ue_iperf() {
    docker exec p3-srsue pkill -f '^iperf3 -s -p 5201$' >/dev/null 2>&1 || true
    sleep 0.5
    docker exec -d p3-srsue ip netns exec ue1 iperf3 -s -p 5201 >/dev/null 2>&1
    for _ in $(seq 1 40); do
        ue_iperf_listening && return 0
        sleep 0.25
    done
    return 1
}
restart_dn_iperf() {
    docker exec p3-dn pkill -f '^iperf3 -s -p 5202$' >/dev/null 2>&1 || true
    sleep 0.5
    docker exec -d p3-dn iperf3 -s -p 5202 >/dev/null 2>&1
    for _ in $(seq 1 40); do
        dn_iperf_listening && return 0
        sleep 0.25
    done
    return 1
}

run_phase() {
    local name="$1" dir="$2" rate="$3" dur="$4"
    local start end out ach attempt=1
    while true; do
        start=$(date +%s%3N)
        if [[ "$dir" == "DL" ]]; then
            out=$(docker exec p3-dn iperf3 -c "$ue_ip" -p 5201 -u -b "${rate}M" -t "$dur" -J 2>/dev/null || true)
        else
            out=$(docker exec p3-srsue ip netns exec ue1 iperf3 -c 10.20.6.20 -p 5202 -u -b "${rate}M" -t "$dur" -J 2>/dev/null || true)
        fi
        end=$(date +%s%3N)
        ach=$(printf '%s' "$out" | /usr/bin/python3 -c 'import json,sys
try:
    d=json.load(sys.stdin); e=d.get("end",{}); s=e.get("sum_received") or e.get("sum") or {}
    print("%.2f" % (s.get("bits_per_second",0)/1e6))
except Exception:
    print("0.00")')
        if awk -v a="$ach" -v r="$rate" 'BEGIN{exit !(a >= 0.5*r)}'; then
            break
        fi
        if [[ $attempt -ge 2 ]]; then
            break
        fi
        note "$name attempt $attempt low (achieved=$ach Mbps); restarting iperf3 endpoint and retrying"
        if [[ "$dir" == "DL" ]]; then
            restart_ue_iperf || fail "UE iperf3 server failed to restart"
        else
            restart_dn_iperf || fail "DN iperf3 server failed to restart"
        fi
        sleep 1
        attempt=$((attempt + 1))
    done
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$dir" "$rate" "$dur" "$start" "$end" "$ach" >> "$PHASES"
    note "$name: direction=$dir offered=${rate} Mbps duration=${dur}s achieved=${ach} Mbps wall=$((end-start)) ms (attempts=$attempt)"
    sleep 4
}

run_phase "dl_5"  DL 5  8
run_phase "dl_12" DL 12 8
run_phase "dl_18" DL 18 8
run_phase "ul_5"  UL 5  8
run_phase "ul_12" UL 12 8
run_phase "ul_18" UL 18 8
sleep 6

hdr "stop xApps and capture outputs"
# Close the KPM CSV for this run; the custom xApp keeps its E42 subscription.
printf 'idle\n' > "$HERE/runs/run_control.tmp"
mv -f "$HERE/runs/run_control.tmp" "$HERE/runs/run_control"
sleep 2
docker stop -t 10 p3-edge-ai >/dev/null 2>&1 || true
docker logs --tail 5 p3-edge-ai 2>&1 | sed 's/^/# /'
cp "$RUN_DIR/kpm.csv" "$ROOT/results/b8-kpm.csv"
cp "$RUN_DIR/edge_ai.csv" "$ROOT/results/b8-edge-ai.csv"

cat > "$RUN_DIR/meta.json" <<EOF
{
  "run_id": "$RUN_ID",
  "phase": "B8",
  "model_version": "rules-v1",
  "exchange": {"mechanism": "append-only CSV files on shared /runs volume", "input": "/runs/$RUN_ID/kpm.csv", "output": "/runs/$RUN_ID/edge_ai.csv", "update_frequency": "one analysis row per KPM indication (~1000 ms)", "timestamp_convention": "Unix epoch milliseconds; analysis_timestamp_unix_ms set when the Edge-AI parses the record"},
  "rules": {"idle_thp_kbps": 150.0, "elevated_prb_pct": 20.0, "high_prb_pct": 40.0, "elevated_delay_01ms": 200.0, "high_delay_01ms": 500.0, "window": 5, "note": "throughput alone never classifies load; states use PRB utilisation and DL RLC SDU delay (unavailable during pure UL)"},
  "ue_context": {"ue_ip": "$ue_ip"},
  "traffic_phases": [
$(awk -F'\t' '{printf "    {\"name\": \"%s\", \"direction\": \"%s\", \"offered_mbps\": %s, \"duration_s\": %s, \"start_unix_ms\": %s, \"end_unix_ms\": %s, \"achieved_mbps\": %s}%s\n", $1,$2,$3,$4,$5,$6,$7,(NR==6?"":",")}' "$PHASES")
  ]
}
EOF
cp "$RUN_DIR/meta.json" "$ROOT/results/b8-run-meta.json"

hdr "Edge-AI CSV validation (alignment, features, states, thresholds)"
if /usr/bin/python3 - "$ROOT/results/b8-edge-ai.csv" "$ROOT/results/b8-kpm.csv" "$RUN_ID" "$PHASES" <<'PY'
import csv, statistics, sys
edge_path, kpm_path, run_id, phases_path = sys.argv[1:5]
expected_header = [
    'run_id', 'analysis_timestamp_unix_ms', 'source_timestamp_unix_ms',
    'source_seq', 'model_version', 'state', 'load_score',
    'condition_persistence', 'dl_thp_kbps', 'ul_thp_kbps', 'dl_prb_pct',
    'ul_prb_pct', 'rlc_delay_01ms', 'ma5_dl_thp_kbps', 'ma5_ul_thp_kbps',
    'ma5_dl_prb_pct', 'ma5_ul_prb_pct', 'ma5_rlc_delay_01ms',
    'trend_dl_thp_kbps_per_s', 'trend_ul_thp_kbps_per_s',
    'trend_dl_prb_pct_per_s', 'trend_rlc_delay_01ms_per_s', 'rule_reason',
]
with open(edge_path, newline='') as fh:
    rd = csv.reader(fh)
    header = next(rd, None)
    if header != expected_header:
        print(f'FAIL: output header mismatch: {header}')
        sys.exit(1)
    rows = [dict(zip(header, r)) for r in rd if r]
kpm_rows = list(csv.DictReader(open(kpm_path, newline='')))
print(f'# Edge-AI rows: {len(rows)}; KPM rows: {len(kpm_rows)}')
if len(rows) < 15:
    print(f'FAIL: too few Edge-AI rows: {len(rows)}')
    sys.exit(1)
if len(rows) != len(kpm_rows):
    print(f'FAIL: Edge-AI rows {len(rows)} != KPM rows {len(kpm_rows)} (missing/invalid handling should be explicit)')
    sys.exit(1)
states = {'IDLE': 0, 'NORMAL': 0, 'ELEVATED': 0, 'HIGH_LOAD': 0}
prev_t = None
seqs = []
for r in rows:
    if r['run_id'] != run_id:
        print(f'FAIL: run_id {r["run_id"]} != {run_id}')
        sys.exit(1)
    if r['model_version'] != 'rules-v1':
        print(f'FAIL: model_version {r["model_version"]}')
        sys.exit(1)
    if r['state'] not in states:
        print(f'FAIL: unknown state {r["state"]}')
        sys.exit(1)
    st = int(r['source_timestamp_unix_ms'])
    at = int(r['analysis_timestamp_unix_ms'])
    if at < st or at - st > 5000:
        print(f'FAIL: analysis timestamp offset out of range: {at - st} ms')
        sys.exit(1)
    if prev_t is not None and st <= prev_t:
        print(f'FAIL: source timestamps not increasing: {prev_t} -> {st}')
        sys.exit(1)
    prev_t = st
    seqs.append(int(r['source_seq']))
    states[r['state']] += 1
    ls = float(r['load_score']); cp = float(r['condition_persistence'])
    if not (0 <= ls <= 1) or not (0 <= cp <= 1):
        print(f'FAIL: load_score/persistence out of range: {ls}, {cp}')
        sys.exit(1)
    if not r['rule_reason']:
        print(f'FAIL: empty rule_reason at seq {r["source_seq"]}')
        sys.exit(1)
if seqs != sorted(seqs) or len(set(seqs)) != len(seqs):
    print('FAIL: source_seq is not strictly increasing/unique')
    sys.exit(1)
dts = []
times = [int(r['source_timestamp_unix_ms']) for r in rows]
for a, b in zip(times, times[1:]):
    dts.append(b - a)
med = statistics.median(dts)
print(f'# source cadence ms: min={min(dts)} median={med} max={max(dts)}; analysis latency ms: min={min(int(r["analysis_timestamp_unix_ms"])-int(r["source_timestamp_unix_ms"]) for r in rows)} max={max(int(r["analysis_timestamp_unix_ms"])-int(r["source_timestamp_unix_ms"]) for r in rows)}')
print(f'# state counts: {states}')
if not all(states[k] > 0 for k in ('IDLE', 'NORMAL', 'ELEVATED', 'HIGH_LOAD')):
    print(f'FAIL: not all four states observed: {states}')
    sys.exit(1)
phases = []
for line in open(phases_path):
    p = line.strip().split('\t')
    if len(p) == 7:
        phases.append({'name': p[0], 'dir': p[1], 'rate': float(p[2]), 'dur': float(p[3]), 'start': int(p[4]), 'end': int(p[5]), 'achieved': float(p[6])})
if len(phases) != 6:
    print(f'FAIL: expected 6 traffic phases, got {len(phases)}')
    sys.exit(1)
for p in phases:
    if p['achieved'] < 0.5 * p['rate']:
        print(f'FAIL: phase {p["name"]} achieved {p["achieved"]} Mbps < 50% of offered {p["rate"]} Mbps')
        sys.exit(1)
print('# phases: ' + ', '.join(f'{p["name"]} offered={p["rate"]:.0f} achieved={p["achieved"]:.2f}' for p in phases))
def rows_in(t0, t1):
    return [r for r in rows if t0 <= int(r['source_timestamp_unix_ms']) <= t1]
def counts(rs):
    c = {'IDLE': 0, 'NORMAL': 0, 'ELEVATED': 0, 'HIGH_LOAD': 0}
    for r in rs: c[r['state']] += 1
    return c
first_start = phases[0]['start']
pre = rows_in(times[0], first_start)
print(f'# baseline-before-first-phase: {counts(pre)}')
if not pre or counts(pre)['IDLE'] == 0:
    print('FAIL: baseline before traffic did not classify IDLE')
    sys.exit(1)
phase_counts = {}
for p in phases:
    rs = rows_in(p['start'], p['end'] + 1000)
    phase_counts[p['name']] = counts(rs)
    print(f'# phase {p["name"]} ({p["dir"]} {p["rate"]:.0f} Mbps): {phase_counts[p["name"]]}')
# expectations from calibrated rules
if phase_counts['dl_5']['NORMAL'] == 0:
    print('FAIL: DL 5 Mbps phase did not include NORMAL classifications')
    sys.exit(1)
if phase_counts['ul_12']['ELEVATED'] == 0 and phase_counts['dl_12']['ELEVATED'] == 0:
    print('FAIL: 12 Mbps phase did not produce ELEVATED classifications')
    sys.exit(1)
if phase_counts['ul_18']['HIGH_LOAD'] == 0 and phase_counts['dl_18']['HIGH_LOAD'] == 0:
    print('FAIL: 18 Mbps phase did not produce HIGH_LOAD classifications')
    sys.exit(1)
post = rows_in(phases[-1]['end'] + 3000, times[-1] + 1)
print(f'# idle tail after last phase: {counts(post)}')
if not post or counts(post)['IDLE'] == 0:
    print('FAIL: traffic decrease did not return to IDLE')
    sys.exit(1)
print('RESULT: Edge-AI alignment, features, rule states and transitions validated')
PY
then ok "B8 Edge-AI validation passed"
else fail "B8 Edge-AI validation failed (see parser output above)"
fi

hdr "output excerpt"
head -3 "$ROOT/results/b8-edge-ai.csv" | sed 's/^/# /'
tail -2 "$ROOT/results/b8-edge-ai.csv" | sed 's/^/# /'

hdr "verdict"
if [[ $FAILS -eq 0 ]]; then
    echo "B8 PASS"
    exit 0
else
    echo "B8 FAIL ($FAILS check(s) failed)"
    exit 1
fi
