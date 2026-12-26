#!/usr/bin/env bash
# =============================================================================
# B9 — Resource-Management xApp gate (rm-rules-v1, DRY_RUN observe-only).
#
# Runs the full chain live: persistent custom KPM xApp (.32) -> Edge-AI (.33)
# -> Resource-Management (.34), while a controlled iperf3 ramp drives IDLE,
# NORMAL, ELEVATED and HIGH_LOAD states. Validates policy self-tests, decision
# records, stability window, cooldown, bounded parameters, target validation,
# two distinct actions, and explicit no-control-request semantics.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/b9-resource-mgmt.txt"
RUN_ID=${B9_RUN_ID:-$(date -u +%Y%m%dT%H%M%SZ)_b9}
RUN_DIR="$HERE/runs/$RUN_ID"
PHASES=/tmp/b9_phases_$RUN_ID.tsv
mkdir -p "$ROOT/results" "$RUN_DIR"
rm -f "$RUN_DIR/kpm.csv" "$RUN_DIR/edge_ai.csv" "$RUN_DIR/rm_decisions.csv" "$RUN_DIR/meta.json" "$PHASES"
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

printf '# B9 — Resource-Management xApp (DRY_RUN observe-only) over live KPM/Edge-AI chain\n# generated: %s\n# host: %s\n# run_id: %s\n' \
    "$(date -Is)" "$(hostname)" "$RUN_ID"

hdr "policy self-tests (selection logic, stability, cooldown, bounds, modes, RC catalog)"
if selftest=$(/usr/bin/python3 "$HERE/xapps/resource_mgmt/test_rm_rules.py" 2>&1); then
    printf '%s\n' "$selftest" | sed 's/^/# /'
    check_contains "$selftest" "SELFTEST PASS" "policy self-tests passed"
else
    printf '%s\n' "$selftest" | sed 's/^/# /'
    fail "policy self-tests failed"
fi

hdr "preconditions"
for c in p3-flexric p3-gnb p3-srsue; do
    [[ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)" == "true" ]] && ok "$c running" || fail "$c not running"
done
ue_ip=$(docker exec p3-srsue ip netns exec ue1 ip -4 -o addr show tun_srsue 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
if [[ -n "$ue_ip" ]]; then ok "UE address inside netns ue1 is $ue_ip"; else fail "no UE address in netns ue1"; fi
if docker exec p3-srsue ip netns exec ue1 ping -c 1 -W 2 10.20.6.20 >/dev/null 2>&1; then ok "UE -> DN reachable"; else fail "UE cannot reach DN 10.20.6.20"; fi

hdr "start chain: persistent KPM xApp -> Edge-AI -> Resource-Management"
if [[ "$(docker inspect -f '{{.State.Running}}' p3-xapp-kpm-custom 2>/dev/null)" != "true" ]]; then
    docker compose -f "$HERE/compose/docker-compose.oran.yaml" --profile xapps up -d --no-build xapp-kpm-custom >/dev/null 2>&1 || true
fi
for _ in $(seq 1 60); do
    docker logs p3-xapp-kpm-custom 2>&1 | grep -q 'XAPP_KPM_P3 subscription_success=1' && break
    sleep 0.5
done
if [[ "$(docker inspect -f '{{.State.Running}}' p3-xapp-kpm-custom 2>/dev/null)" == "true" ]]; then ok "custom KPM xApp running at 10.20.11.32"; else fail "custom KPM xApp not running"; fi
printf '%s\n' "$RUN_ID" > "$HERE/runs/run_control.tmp"
mv -f "$HERE/runs/run_control.tmp" "$HERE/runs/run_control"
for _ in $(seq 1 60); do
    rows=$(wc -l < "$RUN_DIR/kpm.csv" 2>/dev/null || echo 0)
    [[ "${rows:-0}" -ge 2 ]] && break
    sleep 0.5
done
rows=$(wc -l < "$RUN_DIR/kpm.csv" 2>/dev/null || echo 0)
if [[ "${rows:-0}" -ge 2 ]]; then ok "KPM CSV active for run $RUN_ID ($((rows - 1)) data rows so far)"; else fail "KPM xApp did not write run $RUN_ID"; fi

cat > "$RUN_DIR/meta.json" <<EOF
{
  "run_id": "$RUN_ID",
  "phase": "B9",
  "edge_model_version": "rules-v1",
  "policy_version": "rm-rules-v1",
  "mode": "DRY_RUN",
  "policy": {"stability_samples": 3, "cooldown_ms": 8000, "cap_mbps_range": [1.0, 10.0], "rc_action_catalog": "unvalidated (E2SM_RC_STYLE2_QOS never selected)", "actions": {"ELEVATED": "NOTIFY_OPERATOR", "HIGH_LOAD": "APP_RATE_REDUCTION"}},
  "ue_context": {"ue_ip": "$ue_ip"}
}
EOF

docker stop -t 10 p3-edge-ai p3-resource-mgmt >/dev/null 2>&1 || true
docker rm -f p3-edge-ai p3-resource-mgmt >/dev/null 2>&1 || true
if env XAPP_RUN_ID="$RUN_ID" docker compose -f "$HERE/compose/docker-compose.oran.yaml" --profile xapps up -d --no-build --force-recreate edge-ai >/dev/null 2>&1; then
    ok "Edge-AI xApp started at 10.20.11.33"
else
    fail "Edge-AI xApp did not start"
fi
for _ in $(seq 1 60); do
    erows=$(wc -l < "$RUN_DIR/edge_ai.csv" 2>/dev/null || echo 0)
    [[ "${erows:-0}" -ge 2 ]] && break
    sleep 0.5
done
if env XAPP_RUN_ID="$RUN_ID" docker compose -f "$HERE/compose/docker-compose.oran.yaml" --profile xapps up -d --no-build --force-recreate resource-mgmt >/dev/null 2>&1; then
    ok "Resource-Management xApp started at 10.20.11.34"
else
    fail "Resource-Management xApp did not start"
fi
sleep 2
for pair in "p3-edge-ai:10.20.11.33" "p3-resource-mgmt:10.20.11.34"; do
    c=${pair%%:*}; want=${pair##*:}
    ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$c" 2>/dev/null | tr ' ' '\n' | grep -E '^10\.20\.11\.' || true)
    if [[ "$ip" == "$want" ]]; then ok "$c address $want on ran-net"; else fail "$c address expected $want, got '${ip:-none}'"; fi
    if [[ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)" == "true" ]]; then ok "$c running"; else fail "$c not running"; fi
done
for _ in $(seq 1 60); do
    rrows=$(wc -l < "$RUN_DIR/rm_decisions.csv" 2>/dev/null || echo 0)
    [[ "${rrows:-0}" -ge 2 ]] && break
    sleep 0.5
done
if [[ -s "$RUN_DIR/rm_decisions.csv" ]]; then ok "RM decisions CSV created ($(($(wc -l < "$RUN_DIR/rm_decisions.csv") - 1)) rows so far)"; else fail "RM decisions CSV not created"; fi
rmlog=$(docker logs p3-resource-mgmt 2>&1 || true)
check_contains "$rmlog" "RM start run=$RUN_ID policy=rm-rules-v1 mode=DRY_RUN mode_valid=True:valid:DRY_RUN_observe_only" "RM started in validated DRY_RUN mode"
check_contains "$rmlog" "RM input header OK" "RM validated the Edge-AI CSV header"
printf '%s\n' "$rmlog" | head -3 | sed 's/^/# /'

hdr "controlled traffic ramp (iperf3 UDP)"
ue_iperf_listening() {
    if docker exec p3-srsue sh -c 'ip netns exec ue1 grep -qiE "^[[:space:]]*[0-9]+:[[:space:]]*[0-9A-F]+:1451[[:space:]]+[0-9A-F]+:[0-9A-F]+[[:space:]]+0A[[:space:]]" /proc/net/tcp /proc/net/tcp6 2>/dev/null'; then return 0; fi
    docker exec p3-srsue sh -c 'ip netns exec ue1 ss -lntu 2>/dev/null | grep -q ":5201 "'
}
dn_iperf_listening() {
    if docker exec p3-dn sh -c 'grep -qiE "^[[:space:]]*[0-9]+:[[:space:]]*[0-9A-F]+:1452[[:space:]]+[0-9A-F]+:[0-9A-F]+[[:space:]]+0A[[:space:]]" /proc/net/tcp /proc/net/tcp6 2>/dev/null'; then return 0; fi
    docker exec p3-dn sh -c 'ss -lntu 2>/dev/null | grep -q ":5202 "'
}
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
run_phase "ul_12" UL 12 8
run_phase "ul_18" UL 18 8
sleep 8

hdr "close run and collect records"
printf 'idle\n' > "$HERE/runs/run_control.tmp"
mv -f "$HERE/runs/run_control.tmp" "$HERE/runs/run_control"
sleep 2
docker stop -t 10 p3-edge-ai >/dev/null 2>&1 || true
sleep 2
docker stop -t 10 p3-resource-mgmt >/dev/null 2>&1 || true
docker logs --tail 4 p3-edge-ai 2>&1 | sed 's/^/# /'
docker logs --tail 4 p3-resource-mgmt 2>&1 | sed 's/^/# /'
cp "$RUN_DIR/kpm.csv" "$ROOT/results/b9-kpm.csv"
cp "$RUN_DIR/edge_ai.csv" "$ROOT/results/b9-edge-ai.csv"
cp "$RUN_DIR/rm_decisions.csv" "$ROOT/results/b9-rm-decisions.csv"

/usr/bin/python3 - "$RUN_DIR/meta.json" "$PHASES" "$RUN_ID" "$ue_ip" <<'PY'
import json, sys
meta_path, phases_path, run_id, ue_ip = sys.argv[1:5]
meta = json.load(open(meta_path))
phases = []
for line in open(phases_path):
    p = line.strip().split('\t')
    if len(p) == 7:
        phases.append({"name": p[0], "direction": p[1], "offered_mbps": float(p[2]),
                       "duration_s": float(p[3]), "start_unix_ms": int(p[4]),
                       "end_unix_ms": int(p[5]), "achieved_mbps": float(p[6])})
meta["traffic_phases"] = phases
meta["files"] = {"kpm": "results/b9-kpm.csv", "edge_ai": "results/b9-edge-ai.csv", "rm": "results/b9-rm-decisions.csv"}
json.dump(meta, open(meta_path, "w"), indent=2)
PY
cp "$RUN_DIR/meta.json" "$ROOT/results/b9-run-meta.json"

hdr "Resource-Management decision validation"
if /usr/bin/python3 - "$ROOT/results/b9-rm-decisions.csv" "$ROOT/results/b9-edge-ai.csv" "$ROOT/results/b9-kpm.csv" "$RUN_ID" "$PHASES" <<'PY'
import csv, collections, re, sys
rm_path, edge_path, kpm_path, run_id, phases_path = sys.argv[1:6]
EXPECTED_RM = [
    "run_id", "decision_timestamp_unix_ms", "analysis_timestamp_unix_ms",
    "source_seq", "edge_state", "policy_version", "mode", "decision",
    "selected_action", "rejected_action", "target", "trigger_measurement",
    "parameters", "validation_result", "intended_effect", "execution_result",
    "control_request_sent", "stability_count", "cooldown_remaining_ms", "reason",
]
with open(rm_path, newline="") as fh:
    rd = csv.reader(fh)
    h = next(rd, None)
    if h != EXPECTED_RM:
        print(f"FAIL: RM header mismatch: {h}")
        sys.exit(1)
    rows = [dict(zip(h, r)) for r in rd if r]
with open(edge_path, newline="") as fh:
    edge_rows = list(csv.DictReader(fh))
kpm_rows = list(csv.DictReader(open(kpm_path, newline="")))
print(f"# rows: KPM={len(kpm_rows)} Edge-AI={len(edge_rows)} RM={len(rows)}")
if not (len(kpm_rows) == len(edge_rows) == len(rows)):
    print("FAIL: row counts differ across KPM / Edge-AI / RM")
    sys.exit(1)
if len(rows) < 15:
    print("FAIL: too few RM rows")
    sys.exit(1)
allowed_actions = ["NO_ACTION", "NOTIFY_OPERATOR", "APP_RATE_REDUCTION", "E2SM_RC_STYLE2_QOS"]
target_re = re.compile(r"^(application|operator|ue):[A-Za-z0-9_.:@-]{1,100}$")
edge_by_seq = {int(r["source_seq"]): r for r in edge_rows}
dec = collections.Counter()
sel = collections.Counter()
rej = collections.Counter()
reasons = collections.Counter()
selected_ts = []
for r in rows:
    if r["run_id"] != run_id:
        print(f"FAIL: RM run_id unexpected: {r['run_id']}")
        sys.exit(1)
    if r["policy_version"] != "rm-rules-v1":
        print(f"FAIL: policy_version {r['policy_version']}")
        sys.exit(1)
    if r["mode"] != "DRY_RUN":
        print(f"FAIL: mode {r['mode']} != DRY_RUN")
        sys.exit(1)
    if r["control_request_sent"] != "false":
        print(f"FAIL: control_request_sent must be false in every record (seq {r['source_seq']})")
        sys.exit(1)
    if "no control request sent" not in r["execution_result"]:
        print(f"FAIL: execution_result lacks explicit no-control statement (seq {r['source_seq']})")
        sys.exit(1)
    if r["selected_action"] not in allowed_actions or r["rejected_action"] not in allowed_actions + [""]:
        print(f"FAIL: unknown action at seq {r['source_seq']}")
        sys.exit(1)
    if r["selected_action"] == "E2SM_RC_STYLE2_QOS":
        print(f"FAIL: unvalidated RC action was selected at seq {r['source_seq']}")
        sys.exit(1)
    if "edge_state=" not in r["trigger_measurement"] or "ma5_dl_prb_pct=" not in r["trigger_measurement"]:
        print(f"FAIL: triggering measurement incomplete at seq {r['source_seq']}")
        sys.exit(1)
    dec[r["decision"]] += 1
    reasons[r["reason"].split(":")[0]] += 1
    if r["decision"] == "ACTION_SELECTED":
        sel[r["selected_action"]] += 1
        if r["selected_action"] == "NO_ACTION":
            print(f"FAIL: ACTION_SELECTED with NO_ACTION at seq {r['source_seq']}")
            sys.exit(1)
        if int(r["stability_count"]) < 3:
            print(f"FAIL: selected action without stability window at seq {r['source_seq']}")
            sys.exit(1)
        if not r["validation_result"].startswith("valid:"):
            print(f"FAIL: selected action validation not valid at seq {r['source_seq']}")
            sys.exit(1)
        if not target_re.match(r["target"]):
            print(f"FAIL: invalid target '{r['target']}' at seq {r['source_seq']}")
            sys.exit(1)
        params = dict(kv.split("=", 1) for kv in r["parameters"].split(";") if "=" in kv)
        if r["selected_action"] == "APP_RATE_REDUCTION":
            cap = float(params["cap_mbps"])
            if not (1.0 <= cap <= 10.0):
                print(f"FAIL: cap_mbps {cap} out of bounds at seq {r['source_seq']}")
                sys.exit(1)
        if r["selected_action"] == "NOTIFY_OPERATOR" and not params.get("message"):
            print(f"FAIL: NOTIFY_OPERATOR without message at seq {r['source_seq']}")
            sys.exit(1)
        seq = int(r["source_seq"])
        selected_ts.append((seq, int(edge_by_seq[seq]["source_timestamp_unix_ms"]), r["selected_action"]))
        # verify 3 consecutive non-normal/idle states up to this seq
        prior = [edge_by_seq[s]["state"] for s in range(seq - 2, seq + 1) if s in edge_by_seq]
        if len(prior) != 3 or any(s not in ("ELEVATED", "HIGH_LOAD") for s in prior):
            print(f"FAIL: no 3-sample sustained load streak before selected action at seq {seq}: {prior}")
            sys.exit(1)
    if r["decision"] == "ACTION_REJECTED":
        if not r["rejected_action"]:
            print(f"FAIL: rejected record without rejected_action at seq {r['source_seq']}")
            sys.exit(1)
        rej[r["rejected_action"]] += 1
print(f"# decisions: {dict(dec)}")
print(f"# selected actions: {dict(sel)}")
print(f"# rejected candidates: {dict(rej)}")
print(f"# reasons (prefix): {dict(reasons)}")
if sel.get("NOTIFY_OPERATOR", 0) < 1 or sel.get("APP_RATE_REDUCTION", 0) < 1:
    print(f"FAIL: expected both application actions selected, got {dict(sel)}")
    sys.exit(1)
if reasons.get("stability_not_met", 0) < 1:
    print("FAIL: no stability_not_met rejection recorded")
    sys.exit(1)
if reasons.get("cooldown_active", 0) < 1:
    print("FAIL: no cooldown_active rejection recorded")
    sys.exit(1)
if reasons.get("normal_or_idle_load", 0) < 1:
    print("FAIL: no normal/idle NO_ACTION record")
    sys.exit(1)
for (s1, t1, a1), (s2, t2, a2) in zip(selected_ts, selected_ts[1:]):
    if t2 - t1 < 8000 - 150:
        print(f"FAIL: cooldown violated between seq {s1} ({a1}) and seq {s2} ({a2}): {t2 - t1} ms")
        sys.exit(1)
print("# selected actions (seq, source_ts, action): " + ", ".join(str(x) for x in selected_ts))
# check normal/idle tail
last_edge_ts = int(edge_rows[-1]["source_timestamp_unix_ms"])
tail = [r for r in rows if int(edge_by_seq[int(r["source_seq"])]["source_timestamp_unix_ms"]) >= last_edge_ts - 3000]
if not any(r["edge_state"] in ("IDLE", "NORMAL") and r["decision"] == "NO_ACTION" for r in tail):
    print("FAIL: traffic decrease did not return to NO_ACTION on IDLE/NORMAL")
    sys.exit(1)
# phase achieved sanity
phases = []
for line in open(phases_path):
    p = line.strip().split("\t")
    if len(p) == 7:
        phases.append((p[0], float(p[2]), float(p[6])))
for name, offered, ach in phases:
    if ach < 0.5 * offered:
        print(f"FAIL: phase {name} achieved {ach} < 50% of {offered} Mbps")
        sys.exit(1)
print("# phases achieved: " + ", ".join(f"{n}={a:.2f}/{o:.0f}Mbps" for n, o, a in phases))
print("RESULT: RM decisions, stability, cooldown, bounds, two actions and DRY_RUN semantics validated")
PY
then ok "B9 Resource-Management validation passed"
else fail "B9 Resource-Management validation failed (see parser output above)"
fi

hdr "decision sample"
head -3 "$ROOT/results/b9-rm-decisions.csv" | sed 's/^/# /'
grep 'ACTION_SELECTED' "$ROOT/results/b9-rm-decisions.csv" | head -4 | sed 's/^/# /'

hdr "verdict"
if [[ $FAILS -eq 0 ]]; then
    echo "B9 PASS"
    exit 0
else
    echo "B9 FAIL ($FAILS check(s) failed)"
    exit 1
fi
