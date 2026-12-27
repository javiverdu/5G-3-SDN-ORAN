#!/usr/bin/env bash
# =============================================================================
# B10 — integrated experiments: KPM -> Edge-AI -> Resource-Management.
#
# Runs 3 repetitions in each direction (DL and UL) over a baseline / low /
# normal / high / decrease ramp (idle, 5, 12, 18, 5 Mbps, idle), keeping one
# persistent KPM xApp subscription and per-run CSVs. Every run preserves its
# KPM, Edge-AI and RM records; the evaluator aligns them by seq/timestamp and
# reports classification, decision consistency and radio performance
# separately.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/b10-integrated.txt"
BASE_ID=$(date -u +%Y%m%dT%H%M%SZ)_b10
RESULTS_DIR="$ROOT/results/b10"
mkdir -p "$ROOT/results"
rm -rf "$RESULTS_DIR"
mkdir -p "$RESULTS_DIR"
exec > >(tee "$OUT") 2>&1

FAILS=0
ok()   { printf '[ok]   %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*"; FAILS=$((FAILS + 1)); }
note() { printf '[note] %s\n' "$*"; }
hdr()  { printf '\n### %s\n' "$*"; }

printf '# B10 — integrated experiments (baseline/low/normal/high + decrease, 3 reps x 2 directions)\n# generated: %s\n# host: %s\n# base_id: %s\n' \
    "$(date -Is)" "$(hostname)" "$BASE_ID"

hdr "preconditions"
for c in p3-flexric p3-gnb p3-srsue; do
    [[ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)" == "true" ]] && ok "$c running" || fail "$c not running"
done
ue_ip=$(docker exec p3-srsue ip netns exec ue1 ip -4 -o addr show tun_srsue 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
if [[ -n "$ue_ip" ]]; then ok "UE address inside netns ue1 is $ue_ip"; else fail "no UE address in netns ue1"; fi
if docker exec p3-srsue ip netns exec ue1 ping -c 1 -W 2 10.20.6.20 >/dev/null 2>&1; then ok "UE -> DN reachable"; else fail "UE cannot reach DN 10.20.6.20"; fi
if [[ "$(docker inspect -f '{{.State.Running}}' p3-xapp-kpm-custom 2>/dev/null)" != "true" ]]; then
    docker compose -f "$HERE/compose/docker-compose.oran.yaml" --profile xapps up -d --no-build xapp-kpm-custom >/dev/null 2>&1 || true
fi
for _ in $(seq 1 60); do
    docker logs p3-xapp-kpm-custom 2>&1 | grep -q 'XAPP_KPM_P3 subscription_success=1' && break
    sleep 0.5
done
if [[ "$(docker inspect -f '{{.State.Running}}' p3-xapp-kpm-custom 2>/dev/null)" == "true" ]]; then ok "persistent custom KPM xApp running at 10.20.11.32"; else fail "custom KPM xApp not running"; fi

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
if ue_iperf_listening; then ok "UE iperf3 server :5201 listening"; else fail "UE iperf3 server not listening"; fi
if dn_iperf_listening; then ok "DN iperf3 server :5202 listening"; else fail "DN iperf3 server not listening"; fi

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
    local name="$1" dir="$2" rate="$3" dur="$4" ue="$5" phases_file="$6"
    local start end out ach attempt=1
    while true; do
        start=$(date +%s%3N)
        if [[ "$dir" == "DL" ]]; then
            out=$(docker exec p3-dn iperf3 -c "$ue" -p 5201 -u -b "${rate}M" -t "$dur" -J 2>/dev/null || true)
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
        note "  $name attempt $attempt low (achieved=$ach Mbps); restarting iperf3 endpoint and retrying"
        if [[ "$dir" == "DL" ]]; then
            restart_ue_iperf || fail "UE iperf3 server failed to restart"
        else
            restart_dn_iperf || fail "DN iperf3 server failed to restart"
        fi
        sleep 1
        attempt=$((attempt + 1))
    done
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$dir" "$rate" "$dur" "$start" "$end" "$ach" >> "$phases_file"
    note "  $name ($dir ${rate}M ${dur}s): achieved=${ach} Mbps wall=$((end-start)) ms (attempts=$attempt)"
    sleep 1
}

hdr "six integrated runs (3 DL repetitions then 3 UL repetitions)"
for direction in DL UL; do
    for rep in 1 2 3; do
        dtag=$(printf '%s' "$direction" | tr 'A-Z' 'a-z')
        run_id="${BASE_ID}_${dtag}_r${rep}"
        run_dir="$HERE/runs/$run_id"
        phases_file="/tmp/b10_phases_${run_id}.tsv"
        mkdir -p "$run_dir" "$RESULTS_DIR/$run_id"
        rm -f "$run_dir/kpm.csv" "$run_dir/edge_ai.csv" "$run_dir/rm_decisions.csv" "$run_dir/meta.json" "$phases_file"
        printf '\n--- run %s (direction=%s rep=%s) ---\n' "$run_id" "$direction" "$rep"

        printf '%s\n' "$run_id" > "$HERE/runs/run_control.tmp"
        mv -f "$HERE/runs/run_control.tmp" "$HERE/runs/run_control"
        for _ in $(seq 1 60); do
            rows=0; [[ -f "$run_dir/kpm.csv" ]] && rows=$(wc -l < "$run_dir/kpm.csv")
            [[ "${rows:-0}" -ge 2 ]] && break
            sleep 0.5
        done
        rows=0; [[ -f "$run_dir/kpm.csv" ]] && rows=$(wc -l < "$run_dir/kpm.csv")
        if [[ "${rows:-0}" -lt 2 ]]; then
            fail "$run_id: KPM CSV not active"
            continue
        fi

        cat > "$run_dir/meta.json" <<EOF
{
  "run_id": "$run_id",
  "phase": "B10",
  "direction": "$direction",
  "repetition": $rep,
  "edge_model_version": "rules-v1",
  "policy_version": "rm-rules-v1",
  "mode": "DRY_RUN",
  "ue_context": {"ue_ip": "$ue_ip"}
}
EOF
        docker stop -t 10 p3-edge-ai p3-resource-mgmt >/dev/null 2>&1 || true
        docker rm -f p3-edge-ai p3-resource-mgmt >/dev/null 2>&1 || true
        env XAPP_RUN_ID="$run_id" docker compose -f "$HERE/compose/docker-compose.oran.yaml" --profile xapps \
            up -d --no-build --force-recreate edge-ai resource-mgmt >/dev/null 2>&1 || true
        for _ in $(seq 1 60); do
            erows=0; [[ -f "$run_dir/edge_ai.csv" ]] && erows=$(wc -l < "$run_dir/edge_ai.csv")
            rrows=0; [[ -f "$run_dir/rm_decisions.csv" ]] && rrows=$(wc -l < "$run_dir/rm_decisions.csv")
            [[ "${erows:-0}" -ge 2 && "${rrows:-0}" -ge 2 ]] && break
            sleep 0.25
        done
        erows=0; [[ -f "$run_dir/edge_ai.csv" ]] && erows=$(wc -l < "$run_dir/edge_ai.csv")
        rrows=0; [[ -f "$run_dir/rm_decisions.csv" ]] && rrows=$(wc -l < "$run_dir/rm_decisions.csv")
        if [[ "${erows:-0}" -lt 2 || "${rrows:-0}" -lt 2 ]]; then
            fail "$run_id: Edge-AI/RM not producing rows (edge=$erows rm=$rrows)"
        else
            ok "$run_id: chain up (KPM=$((rows-1)), edge=$((erows-1)), rm=$((rrows-1)) rows)"
        fi
        sleep 6
        run_phase "low"      "$direction" 5  8 "$ue_ip" "$phases_file"
        run_phase "normal"   "$direction" 12 8 "$ue_ip" "$phases_file"
        run_phase "high"     "$direction" 18 8 "$ue_ip" "$phases_file"
        run_phase "decrease" "$direction" 5  8 "$ue_ip" "$phases_file"
        sleep 6
        printf 'idle\n' > "$HERE/runs/run_control.tmp"
        mv -f "$HERE/runs/run_control.tmp" "$HERE/runs/run_control"
        sleep 2
        docker stop -t 10 p3-edge-ai >/dev/null 2>&1 || true
        sleep 1
        docker stop -t 10 p3-resource-mgmt >/dev/null 2>&1 || true
        cp "$run_dir/kpm.csv" "$RESULTS_DIR/$run_id/kpm.csv" 2>/dev/null || true
        cp "$run_dir/edge_ai.csv" "$RESULTS_DIR/$run_id/edge_ai.csv" 2>/dev/null || true
        cp "$run_dir/rm_decisions.csv" "$RESULTS_DIR/$run_id/rm_decisions.csv" 2>/dev/null || true
        /usr/bin/python3 - "$run_dir/meta.json" "$phases_file" <<'PY'
import json, sys
meta_path, phases_path = sys.argv[1], sys.argv[2]
meta = json.load(open(meta_path))
phases = []
for line in open(phases_path):
    p = line.strip().split('\t')
    if len(p) == 7:
        phases.append({"name": p[0], "direction": p[1], "offered_mbps": float(p[2]),
                       "duration_s": float(p[3]), "start_unix_ms": int(p[4]),
                       "end_unix_ms": int(p[5]), "achieved_mbps": float(p[6])})
meta["traffic_phases"] = phases
meta["thresholds_edge"] = {"idle_thp_kbps": 150.0, "elevated_prb_pct": 20.0,
                           "high_prb_pct": 40.0, "elevated_delay_01ms": 200.0,
                           "high_delay_01ms": 500.0, "window": 5}
meta["thresholds_rm"] = {"stability_samples": 3, "cooldown_ms": 8000}
json.dump(meta, open(meta_path, "w"), indent=2)
PY
        cp "$run_dir/meta.json" "$RESULTS_DIR/$run_id/meta.json"
        nsel=$(grep -c ',ACTION_SELECTED,' "$RESULTS_DIR/$run_id/rm_decisions.csv" 2>/dev/null || true)
        note "  stored: results/b10/$run_id (RM ACTION_SELECTED rows=$nsel)"
    done
done

hdr "aligned evaluation: classification, decision consistency and radio performance"
if /usr/bin/python3 - "$RESULTS_DIR" "$ROOT/results/b10-summary.json" "$ROOT/results/b10-classification.csv" "$ROOT/results/b10-radio.csv" "$BASE_ID" <<'PY'
import csv, collections, json, os, re, statistics, sys
results_dir, summary_path, class_csv, radio_csv, base_id = sys.argv[1:6]
run_dirs = sorted(d for d in os.listdir(results_dir) if os.path.isdir(os.path.join(results_dir, d)))
if len(run_dirs) < 6:
    print(f"FAIL: expected 6 runs, found {len(run_dirs)}: {run_dirs}")
    sys.exit(1)

RM_FIELDS = ["run_id", "decision_timestamp_unix_ms", "analysis_timestamp_unix_ms",
             "source_seq", "edge_state", "policy_version", "mode", "decision",
             "selected_action", "rejected_action", "target", "trigger_measurement",
             "parameters", "validation_result", "intended_effect", "execution_result",
             "control_request_sent", "stability_count", "cooldown_remaining_ms", "reason"]
EDGE_FIELDS = ["run_id", "analysis_timestamp_unix_ms", "source_timestamp_unix_ms",
               "source_seq", "model_version", "state", "load_score",
               "condition_persistence", "dl_thp_kbps", "ul_thp_kbps", "dl_prb_pct",
               "ul_prb_pct", "rlc_delay_01ms", "ma5_dl_thp_kbps", "ma5_ul_thp_kbps",
               "ma5_dl_prb_pct", "ma5_ul_prb_pct", "ma5_rlc_delay_01ms",
               "trend_dl_thp_kbps_per_s", "trend_ul_thp_kbps_per_s",
               "trend_dl_prb_pct_per_s", "trend_rlc_delay_01ms_per_s", "rule_reason"]
KPM_FIELDS = ["run_id", "timestamp_unix_ms", "seq", "granularity_ms", "names_source",
              "DRB.UEThpDl[kbps]", "DRB.UEThpUl[kbps]", "RRU.PrbTotDl[%]",
              "RRU.PrbTotUl[%]", "DRB.RlcSduDelayDl[0.1ms]"]
LEVEL = {"IDLE": 0, "NORMAL": 0, "ELEVATED": 1, "HIGH_LOAD": 2}
def num(v):
    try:
        if v in ("", "unavailable", None):
            return None
        return float(v)
    except (ValueError, TypeError):
        return None

def read_csv(path, expected):
    with open(path, newline="") as fh:
        rd = csv.reader(fh)
        h = next(rd, None)
        if h != expected:
            raise RuntimeError(f"header mismatch in {path}: {h}")
        return [dict(zip(h, r)) for r in rd if r]

class_rows = []
radio_rows = []
runs_meta = []
class_samples = []  # (run, direction, rep, segment, expected, pred_state)
phase_stats = []
decision_rows = []
action_map_errors = []
selected_per_run = collections.defaultdict(list)
rejected_reasons = collections.Counter()
run_action_counts = collections.Counter()
runs_with_action = 0
cooldown_violations = 0
dr = {"DL": collections.defaultdict(list), "UL": collections.defaultdict(list)}

for rd_name in run_dirs:
    rdir = os.path.join(results_dir, rd_name)
    meta = json.load(open(os.path.join(rdir, "meta.json")))
    direction = meta["direction"]
    rep = meta["repetition"]
    phases = meta["traffic_phases"]
    kpm = read_csv(os.path.join(rdir, "kpm.csv"), KPM_FIELDS)
    edge = read_csv(os.path.join(rdir, "edge_ai.csv"), EDGE_FIELDS)
    rm = read_csv(os.path.join(rdir, "rm_decisions.csv"), RM_FIELDS)
    if not (len(kpm) == len(edge) == len(rm)):
        print(f"FAIL: {rd_name}: row counts KPM={len(kpm)} edge={len(edge)} rm={len(rm)}")
        sys.exit(1)
    if len(kpm) < 25:
        print(f"FAIL: {rd_name}: only {len(kpm)} rows")
        sys.exit(1)
    # alignment by source_seq / seq
    if [int(r["seq"]) for r in kpm] != [int(r["source_seq"]) for r in edge] or \
       [int(r["source_seq"]) for r in edge] != [int(r["source_seq"]) for r in rm]:
        print(f"FAIL: {rd_name}: KPM/Edge/RM source seq not aligned")
        sys.exit(1)
    kpm_by_seq = {int(r["seq"]): r for r in kpm}
    edge_by_seq = {int(r["source_seq"]): r for r in edge}
    # timestamp ordering and RM DRY_RUN invariants
    prev = None
    last_sel_ts = None
    for r in rm:
        if r["run_id"] != rd_name or r["policy_version"] != "rm-rules-v1" or r["mode"] != "DRY_RUN":
            print(f"FAIL: {rd_name}: bad RM run/policy/mode at seq {r['source_seq']}")
            sys.exit(1)
        if r["control_request_sent"] != "false" or "no control request sent" not in r["execution_result"]:
            print(f"FAIL: {rd_name}: DRY_RUN semantics broken at seq {r['source_seq']}")
            sys.exit(1)
        if r["selected_action"] == "E2SM_RC_STYLE2_QOS":
            print(f"FAIL: {rd_name}: unvalidated RC action selected")
            sys.exit(1)
        rejected_reasons[r["reason"].split(":")[0]] += 1
        seq = int(r["source_seq"])
        ets = int(edge_by_seq[seq]["source_timestamp_unix_ms"])
        if prev is not None and ets <= prev:
            print(f"FAIL: {rd_name}: non-increasing timestamps")
            sys.exit(1)
        prev = ets
        if r["decision"] == "ACTION_SELECTED":
            st = r["edge_state"]
            want = {"ELEVATED": "NOTIFY_OPERATOR", "HIGH_LOAD": "APP_RATE_REDUCTION"}.get(st)
            if want != r["selected_action"]:
                action_map_errors.append((rd_name, seq, st, r["selected_action"]))
            if int(r["stability_count"]) < 3 or not r["validation_result"].startswith("valid:"):
                action_map_errors.append((rd_name, seq, "stability_or_validation", r["stability_count"]))
            if last_sel_ts is not None and ets - last_sel_ts < 8000 - 150:
                cooldown_violations += 1
            last_sel_ts = ets
            selected_per_run[rd_name].append((seq, ets, st, r["selected_action"], r["parameters"], r["target"]))
            run_action_counts[r["selected_action"]] += 1
        decision_rows.append(r)
    if selected_per_run.get(rd_name):
        runs_with_action += 1

    # Radio measurements during each traffic phase (all kpm rows in [start,end]).
    for ph in phases:
        if ph["achieved_mbps"] < 0.5 * ph["offered_mbps"]:
            print(f"FAIL: {rd_name}: phase {ph['name']} achieved {ph['achieved_mbps']} < 50% of {ph['offered_mbps']} Mbps")
            sys.exit(1)
        rs = [r for r in kpm if ph["start_unix_ms"] <= int(r["timestamp_unix_ms"]) <= ph["end_unix_ms"]]
        if not rs:
            print(f"FAIL: {rd_name}: phase {ph['name']} has no KPM rows in its window")
            sys.exit(1)
        dlthp = [num(r["DRB.UEThpDl[kbps]"]) for r in rs if num(r["DRB.UEThpDl[kbps]"]) is not None]
        ulthp = [num(r["DRB.UEThpUl[kbps]"]) for r in rs if num(r["DRB.UEThpUl[kbps]"]) is not None]
        dlprb = [num(r["RRU.PrbTotDl[%]"]) for r in rs if num(r["RRU.PrbTotDl[%]"]) is not None]
        ulprb = [num(r["RRU.PrbTotUl[%]"]) for r in rs if num(r["RRU.PrbTotUl[%]"]) is not None]
        dly = [num(r["DRB.RlcSduDelayDl[0.1ms]"]) for r in rs if num(r["DRB.RlcSduDelayDl[0.1ms]"]) is not None]
        row = {
            "run_id": rd_name, "direction": direction, "repetition": rep,
            "phase": ph["name"], "offered_mbps": ph["offered_mbps"],
            "achieved_mbps": ph["achieved_mbps"], "kpm_rows": len(rs),
            "kpm_dl_thp_mean_kbps": round(statistics.mean(dlthp), 1) if dlthp else "",
            "kpm_ul_thp_mean_kbps": round(statistics.mean(ulthp), 1) if ulthp else "",
            "kpm_dl_prb_max_pct": max(dlprb) if dlprb else "",
            "kpm_ul_prb_max_pct": max(ulprb) if ulprb else "",
            "kpm_rlc_delay_max_01ms": max(dly) if dly else "",
        }
        radio_rows.append(row)
        dr[direction][ph["name"]].append(row)

    # Classification evaluation segments.
    def eval_segment(seg, expected, rows, match_rule):
        if not rows:
            return
        counts = collections.Counter(r["state"] for r in rows)
        if match_rule == "exact":
            matched = sum(1 for r in rows if r["state"] == expected)
        elif match_rule == "elevated_or_high":
            matched = sum(1 for r in rows if r["state"] in ("ELEVATED", "HIGH_LOAD"))
        elif match_rule == "non_high":
            matched = sum(1 for r in rows if r["state"] in ("IDLE", "NORMAL"))
        else:
            raise RuntimeError(f"unknown match rule {match_rule}")
        class_rows.append({
            "run_id": rd_name, "direction": direction, "repetition": rep,
            "segment": seg, "expected": expected, "rows": len(rows),
            "IDLE": counts.get("IDLE", 0), "NORMAL": counts.get("NORMAL", 0),
            "ELEVATED": counts.get("ELEVATED", 0), "HIGH_LOAD": counts.get("HIGH_LOAD", 0),
            "matched": matched, "accuracy": round(matched / len(rows), 3), "match_rule": match_rule,
        })
        for r in rows:
            class_samples.append((rd_name, direction, rep, seg, expected, r["state"], match_rule))
    first_start = phases[0]["start_unix_ms"]
    base_rows = [r for r in edge if int(r["source_timestamp_unix_ms"]) < first_start]
    for ph in phases:
        rs = [r for r in edge if ph["start_unix_ms"] + 5000 <= int(r["source_timestamp_unix_ms"]) <= ph["end_unix_ms"]]
        if not rs:
            print(f"FAIL: {rd_name}: phase {ph['name']} has no Edge-AI steady-window rows")
            sys.exit(1)
        if ph["name"] in ("low", "decrease"):
            eval_segment(ph["name"], "NORMAL", rs, "exact")
        elif ph["name"] == "normal":
            eval_segment(ph["name"], "ELEVATED_OR_HIGH", rs, "elevated_or_high")
        elif ph["name"] == "high":
            eval_segment(ph["name"], "HIGH_LOAD", rs, "exact")
    eval_segment("baseline", "IDLE", base_rows, "exact")
    last_end = phases[-1]["end_unix_ms"]
    tail_rows = [r for r in edge if int(r["source_timestamp_unix_ms"]) >= last_end + 3000]
    eval_segment("recovery", "NON_HIGH", tail_rows, "non_high")
    print(f"# {rd_name}: rows={len(kpm)} direction={direction} rep={rep} "
          f"actions={[a[3] for a in selected_per_run.get(rd_name, [])]} "
          f"achieved={[round(p['achieved_mbps'],2) for p in phases]}")
    runs_meta.append({"run_id": rd_name, "direction": direction, "repetition": rep,
                      "rows": len(kpm), "meta": meta})

if action_map_errors:
    print(f"FAIL: action mapping/stability errors: {action_map_errors[:5]}")
    sys.exit(1)
if cooldown_violations:
    print(f"FAIL: cooldown violations: {cooldown_violations}")
    sys.exit(1)
if runs_with_action < 4:
    print(f"FAIL: only {runs_with_action}/6 runs selected an action")
    sys.exit(1)

def agg(metric_fn):
    return metric_fn()

def score(expected, pred, rule):
    if rule == "elevated_or_high":
        return pred in ("ELEVATED", "HIGH_LOAD")
    if rule == "non_high":
        return pred in ("IDLE", "NORMAL")
    return pred == expected

metrics = {}
for label in ("IDLE", "NORMAL", "ELEVATED_OR_HIGH", "HIGH_LOAD", "NON_HIGH"):
    sam = [s for s in class_samples if s[4] == label]
    if not sam:
        continue
    ok_n = sum(1 for s in sam if score(s[4], s[5], s[6]))
    metrics[label] = {"samples": len(sam), "matched": ok_n, "accuracy": round(ok_n / len(sam), 3)}
# within-one-level accuracy on graded traffic segments (baseline, low, normal, high, decrease)
graded = [s for s in class_samples if s[3] in ("baseline", "low", "normal", "high", "decrease")]
expected_level = {"IDLE": 0, "NORMAL": 0, "ELEVATED_OR_HIGH": 1, "HIGH_LOAD": 2}
within = 0
for s in graded:
    el = expected_level[s[4]]
    pl = LEVEL[s[5]]
    d = 0 if (s[4] == "ELEVATED_OR_HIGH" and pl >= 1) else abs(pl - el)
    if d <= 1:
        within += 1
within_acc = round(within / len(graded), 3) if graded else 0.0
print("# classification metrics: " + json.dumps(metrics, sort_keys=True))
print(f"# graded samples={len(graded)} within-one-level accuracy={within_acc}")
conf = collections.Counter((s[4], s[5]) for s in class_samples)
print("# confusion (expected -> predicted): " + json.dumps({f"{k[0]}->{k[1]}": v for k, v in sorted(conf.items())}))
if metrics.get("IDLE", {}).get("accuracy", 0) < 0.8:
    print("FAIL: baseline IDLE accuracy < 0.8")
    sys.exit(1)
if metrics.get("NORMAL", {}).get("accuracy", 0) < 0.55:
    print("FAIL: low/decrease NORMAL accuracy < 0.55")
    sys.exit(1)
if metrics.get("ELEVATED_OR_HIGH", {}).get("accuracy", 0) < 0.8:
    print("FAIL: normal 12 Mbps elevated-or-high detection < 0.8")
    sys.exit(1)
if metrics.get("HIGH_LOAD", {}).get("accuracy", 0) < 0.6:
    print("FAIL: high HIGH_LOAD accuracy < 0.6")
    sys.exit(1)
if metrics.get("NON_HIGH", {}).get("accuracy", 0) < 0.75:
    print("FAIL: recovery tail non-high accuracy < 0.75")
    sys.exit(1)
if within_acc < 0.85:
    print(f"FAIL: within-one-level accuracy {within_acc} < 0.85")
    sys.exit(1)

# Decision consistency summary
print(f"# RM runs with at least one ACTION_SELECTED: {runs_with_action}/6; "
      f"selected counts={dict(run_action_counts)}; rejected reason prefixes={dict(rejected_reasons)}")
for rd_name in run_dirs:
    acts = selected_per_run.get(rd_name, [])
    if acts:
        print(f"#   {rd_name}: " + "; ".join(f"seq={a[0]} state={a[2]} action={a[3]} params={a[4]}" for a in acts))
if len(set(run_action_counts)) < 1:
    print("FAIL: no actions observed")
    sys.exit(1)

# Radio performance summary by direction/phase
radio_summary = {}
for direction in ("DL", "UL"):
    radio_summary[direction] = {}
    for name in ("low", "normal", "high", "decrease"):
        rs = dr[direction][name]
        def avg_col(col):
            vals = [float(r[col]) for r in rs if r[col] != ""]
            return round(statistics.mean(vals), 2) if vals else None
        def max_col(col):
            vals = [float(r[col]) for r in rs if r[col] != ""]
            return round(max(vals), 2) if vals else None
        radio_summary[direction][name] = {
            "reps": len(rs),
            "offered_mbps_mean": avg_col("offered_mbps"),
            "achieved_mbps_mean": avg_col("achieved_mbps"),
            "kpm_dl_thp_mean_kbps": avg_col("kpm_dl_thp_mean_kbps"),
            "kpm_ul_thp_mean_kbps": avg_col("kpm_ul_thp_mean_kbps"),
            "kpm_dl_prb_max_pct": max_col("kpm_dl_prb_max_pct"),
            "kpm_ul_prb_max_pct": max_col("kpm_ul_prb_max_pct"),
            "kpm_rlc_delay_max_01ms": max_col("kpm_rlc_delay_max_01ms"),
        }
    print(f"# radio {direction}: " + json.dumps(radio_summary[direction], sort_keys=True))
# radio sanity: high phase shows more RAN load than low phase in each direction
dl_low = radio_summary["DL"]["low"]; dl_high = radio_summary["DL"]["high"]
if not (dl_high["kpm_dl_thp_mean_kbps"] > dl_low["kpm_dl_thp_mean_kbps"] and
        dl_high["kpm_dl_prb_max_pct"] > dl_low["kpm_dl_prb_max_pct"]):
    print("FAIL: DL radio load not higher in high phase than low phase")
    sys.exit(1)
ul_low = radio_summary["UL"]["low"]; ul_high = radio_summary["UL"]["high"]
if not (ul_high["kpm_ul_thp_mean_kbps"] > ul_low["kpm_ul_thp_mean_kbps"] and
        ul_high["kpm_ul_prb_max_pct"] > ul_low["kpm_ul_prb_max_pct"]):
    print("FAIL: UL radio load not higher in high phase than low phase")
    sys.exit(1)

# Write aggregate CSVs
with open(class_csv, "w", newline="") as fh:
    w = csv.DictWriter(fh, fieldnames=["run_id", "direction", "repetition", "segment",
                                       "expected", "rows", "IDLE", "NORMAL", "ELEVATED",
                                       "HIGH_LOAD", "matched", "accuracy", "match_rule"])
    w.writeheader()
    w.writerows(class_rows)
with open(radio_csv, "w", newline="") as fh:
    w = csv.DictWriter(fh, fieldnames=["run_id", "direction", "repetition", "phase",
                                       "offered_mbps", "achieved_mbps", "kpm_rows",
                                       "kpm_dl_thp_mean_kbps", "kpm_ul_thp_mean_kbps",
                                       "kpm_dl_prb_max_pct", "kpm_ul_prb_max_pct",
                                       "kpm_rlc_delay_max_01ms"])
    w.writeheader()
    w.writerows(radio_rows)
summary = {
    "base_id": base_id,
    "runs": [{"run_id": r["run_id"], "direction": r["direction"],
              "repetition": r["repetition"], "rows": r["rows"]} for r in runs_meta],
    "classification": {"metrics": metrics, "within_one_level_accuracy": within_acc,
                       "graded_samples": len(graded),
                       "confusion": {f"{k[0]}->{k[1]}": v for k, v in sorted(conf.items())}},
    "decisions": {"runs_with_action": runs_with_action, "selected_counts": dict(run_action_counts),
                  "rejected_reason_prefixes": dict(rejected_reasons),
                  "dry_run_only": True, "control_request_sent": False,
                  "actions_by_run": {k: [{"seq": a[0], "source_timestamp_unix_ms": a[1],
                                          "state": a[2], "action": a[3],
                                          "parameters": a[4], "target": a[5]} for a in v]
                                     for k, v in selected_per_run.items()}},
    "radio": radio_summary,
    "limitations": [
        "Single UE (one PDU session); no multi-UE contention, fairness or slicing.",
        "KPM Style 1 / Format 1 is E2-node level; reports carry no UE identifier.",
        "RLC SDU delay is DL only and unavailable when no DL traffic exists.",
        "Edge-AI is a deterministic rule baseline (rules-v1); no ML model or probability is claimed.",
        "Resource-Management runs only in DRY_RUN; no control request or relay is executed, so no throughput/latency improvement is claimed.",
        "E2SM-RC Control Style 2 action remains unvalidated against OCUDU; the RC action catalog entry is never selected (B11 optional).",
        "Offered 12 Mbps in DL is near the observed cell capacity (~12.8 Mbps at 40 % PRB) so its label boundary is ELEVATED/HIGH_LOAD.",
        "KPM report cadence has jitter (~1.06-1.08 s in 1000 ms subscriptions).",
    ],
}
json.dump(summary, open(summary_path, "w"), indent=2)
print("RESULT: B10 integrated runs aligned; classification, decision consistency and radio metrics validated")
PY
then ok "B10 evaluation passed"
else fail "B10 evaluation failed (see evaluator output above)"
fi

hdr "verdict"
if [[ $FAILS -eq 0 ]]; then
    echo "B10 PASS"
    exit 0
else
    echo "B10 FAIL ($FAILS check(s) failed)"
    exit 1
fi
