#!/usr/bin/env python3
"""Resource-Management xApp for Project 3 Scenario B (B9, DRY_RUN only).

Consumes the structured Edge-AI CSV (/runs/<run_id>/edge_ai.csv), applies the
transparent policy rm-rules-v1 with a stability window and cooldown, and emits
one structured decision record per Edge-AI analysis row to
/runs/<run_id>/rm_decisions.csv.

Mandatory behaviour:
- DRY_RUN is observe-only: every record stores control_request_sent=false and
  execution_result stating that no control request or relay was executed.
- The policy uses load classification plus PRB utilisation and DL RLC SDU delay
  (never throughput alone); IDLE/NORMAL produce NO_ACTION.
- ELEVATED sustained for >=3 analyses recommends NOTIFY_OPERATOR (application
  advisory); HIGH_LOAD sustained for >=3 analyses recommends APP_RATE_REDUCTION
  with a bounded cap_mbps in [1, 10] Mbps. Cooldown 8 s suppresses repeats and
  records the rejected candidate and reason.
- The action catalog also contains E2SM_RC_STYLE2_QOS, but it is explicitly
  unvalidated in this deployment (no exact E2SM-RC Control Style 2 action was
  validated against OCUDU) and can never be selected or executed here.
"""

import argparse
import csv
import ipaddress
import json
import math
import os
import re
import signal
import sys
import time

POLICY_VERSION = "rm-rules-v1"
DEFAULT_MODE = "DRY_RUN"
STABILITY_SAMPLES = 3
COOLDOWN_MS = 8000
CAP_MIN_MBPS = 1.0
CAP_MAX_MBPS = 10.0

ACTIONS = {
    "NO_ACTION": {"class": "none", "validated": True, "control_plane": False},
    "NOTIFY_OPERATOR": {"class": "application_advisory", "validated": True, "control_plane": False},
    "APP_RATE_REDUCTION": {"class": "application_advisory", "validated": True, "control_plane": False},
    "E2SM_RC_STYLE2_QOS": {
        "class": "control_plane",
        "validated": False,
        "control_plane": True,
        "reason": "rc_action_not_validated: no exact E2SM-RC Control Style 2 action validated against OCUDU (B11 optional)",
    },
}
ALLOWED_MODES = {"DRY_RUN"}
TARGET_RE = re.compile(r"^(application|operator|ue):[A-Za-z0-9_.:@-]{1,100}$")

INPUT_FIELDS = [
    "run_id", "analysis_timestamp_unix_ms", "source_timestamp_unix_ms",
    "source_seq", "model_version", "state", "load_score",
    "condition_persistence", "dl_thp_kbps", "ul_thp_kbps", "dl_prb_pct",
    "ul_prb_pct", "rlc_delay_01ms", "ma5_dl_thp_kbps", "ma5_ul_thp_kbps",
    "ma5_dl_prb_pct", "ma5_ul_prb_pct", "ma5_rlc_delay_01ms",
    "trend_dl_thp_kbps_per_s", "trend_ul_thp_kbps_per_s",
    "trend_dl_prb_pct_per_s", "trend_rlc_delay_01ms_per_s", "rule_reason",
]
OUTPUT_FIELDS = [
    "run_id", "decision_timestamp_unix_ms", "analysis_timestamp_unix_ms",
    "source_seq", "edge_state", "policy_version", "mode", "decision",
    "selected_action", "rejected_action", "target", "trigger_measurement",
    "parameters", "validation_result", "intended_effect", "execution_result",
    "control_request_sent", "stability_count", "cooldown_remaining_ms", "reason",
]

STOP = False


def _sig(signum, _frame):
    global STOP
    STOP = True


signal.signal(signal.SIGTERM, _sig)
signal.signal(signal.SIGINT, _sig)


def parse_float(text):
    if text is None:
        return None
    try:
        v = float(str(text).strip())
    except ValueError:
        return None
    if math.isnan(v) or math.isinf(v):
        return None
    return v


def validate_mode(mode):
    if mode in ALLOWED_MODES:
        return True, "valid:DRY_RUN_observe_only"
    return False, f"mode_not_enabled:{mode}"


def validate_target(target):
    if not target or not TARGET_RE.match(target):
        return False, "target_invalid"
    return True, "valid"


def validate_action(action, params):
    if action not in ACTIONS:
        return False, "unknown_action"
    meta = ACTIONS[action]
    if not meta["validated"]:
        return False, meta.get("reason", "action_not_validated")
    if action == "NO_ACTION":
        return True, "valid"
    if action == "NOTIFY_OPERATOR":
        if not params.get("message"):
            return False, "parameter_missing:message"
        return True, "valid"
    if action == "APP_RATE_REDUCTION":
        cap = parse_float(params.get("cap_mbps"))
        if cap is None:
            return False, "parameter_missing:cap_mbps"
        if not (CAP_MIN_MBPS <= cap <= CAP_MAX_MBPS):
            return False, f"parameter_out_of_range:cap_mbps={cap}"
        return True, "valid"
    return False, "unsupported_action"


def state_level(edge_state):
    return {"IDLE": 0, "NORMAL": 0, "ELEVATED": 1, "HIGH_LOAD": 2}.get(edge_state, -1)


def candidate_for(edge_state):
    if edge_state == "ELEVATED":
        return "NOTIFY_OPERATOR"
    if edge_state == "HIGH_LOAD":
        return "APP_RATE_REDUCTION"
    return None


def build_parameters(action, row):
    if action == "NOTIFY_OPERATOR":
        return {"message": "sustained_elevated_ran_load"}
    if action == "APP_RATE_REDUCTION":
        dl = parse_float(row.get("ma5_dl_thp_kbps")) or parse_float(row.get("dl_thp_kbps")) or 0.0
        ul = parse_float(row.get("ma5_ul_thp_kbps")) or parse_float(row.get("ul_thp_kbps")) or 0.0
        observed = max(dl, ul)
        cap = round(max(CAP_MIN_MBPS, min(CAP_MAX_MBPS, 0.5 * observed / 1000.0)), 1)
        return {
            "cap_mbps": f"{cap:.1f}",
            "observed_thp_kbps": f"{observed:.1f}",
            "basis": "50pct_of_recent_moving_average",
        }
    return {}


def choose_target(action, meta):
    ue_ip = None
    if isinstance(meta, dict):
        ue = meta.get("ue_context", {})
        if isinstance(ue, dict) and ue.get("ue_ip"):
            try:
                ue_ip = str(ipaddress.ip_address(str(ue["ue_ip"])))
            except ValueError:
                ue_ip = None
    if action == "NOTIFY_OPERATOR":
        return "operator:edge-console"
    if action == "APP_RATE_REDUCTION":
        return f"application:ue-data-flow@{ue_ip}" if ue_ip else "application:ue-data-flow"
    return ""


def params_to_string(params):
    return ";".join(f"{k}={v}" for k, v in params.items())


def trigger_string(row):
    return ";".join([
        f"edge_state={row.get('state')}",
        f"load_score={row.get('load_score')}",
        f"ma5_dl_thp_kbps={row.get('ma5_dl_thp_kbps')}",
        f"ma5_ul_thp_kbps={row.get('ma5_ul_thp_kbps')}",
        f"ma5_dl_prb_pct={row.get('ma5_dl_prb_pct')}",
        f"ma5_ul_prb_pct={row.get('ma5_ul_prb_pct')}",
        f"ma5_rlc_delay_01ms={row.get('ma5_rlc_delay_01ms')}",
    ])


class ResourcePolicy:
    def __init__(self, mode=DEFAULT_MODE, stability=STABILITY_SAMPLES, cooldown_ms=COOLDOWN_MS):
        self.mode = mode
        self.stability = stability
        self.cooldown_ms = cooldown_ms
        self.streak = 0
        self.last_action_ts = None
        self.last_action = None
        self.actions_selected = 0

    def step(self, row, meta):
        state = str(row.get("state", ""))
        level = state_level(state)
        ts = int(row["source_timestamp_unix_ms"])
        if level >= 1:
            self.streak += 1
        else:
            self.streak = 0
        candidate = candidate_for(state)
        cooldown_remaining = 0
        if self.last_action_ts is not None:
            cooldown_remaining = max(0, self.cooldown_ms - (ts - self.last_action_ts))

        rec = {
            "run_id": row["run_id"],
            "decision_timestamp_unix_ms": int(time.time() * 1000),
            "analysis_timestamp_unix_ms": int(row["analysis_timestamp_unix_ms"]),
            "source_seq": int(row["source_seq"]),
            "edge_state": state,
            "policy_version": POLICY_VERSION,
            "mode": self.mode,
            "decision": "NO_ACTION",
            "selected_action": "NO_ACTION",
            "rejected_action": "",
            "target": "",
            "trigger_measurement": trigger_string(row),
            "parameters": "",
            "validation_result": "not_applicable",
            "intended_effect": "none",
            "execution_result": "dry_run: no control request sent; observe only",
            "control_request_sent": "false",
            "stability_count": str(self.streak),
            "cooldown_remaining_ms": str(cooldown_remaining),
            "reason": "",
        }

        if candidate is None:
            rec["decision"] = "NO_ACTION"
            rec["reason"] = "normal_or_idle_load"
            return rec

        if self.streak < self.stability:
            rec.update({
                "decision": "ACTION_REJECTED",
                "selected_action": "NO_ACTION",
                "rejected_action": candidate,
                "reason": f"stability_not_met:streak={self.streak}/{self.stability}",
                "validation_result": "not_evaluated_stability",
            })
            return rec

        if cooldown_remaining > 0:
            rec.update({
                "decision": "ACTION_REJECTED",
                "selected_action": "NO_ACTION",
                "rejected_action": candidate,
                "reason": f"cooldown_active:remaining_ms={cooldown_remaining}",
                "validation_result": "not_evaluated_cooldown",
            })
            return rec

        mode_ok, mode_reason = validate_mode(self.mode)
        params = build_parameters(candidate, row)
        target = choose_target(candidate, meta)
        target_ok, target_reason = validate_target(target)
        action_ok, action_reason = validate_action(candidate, params)
        if not mode_ok:
            rec.update({"decision": "ACTION_REJECTED", "rejected_action": candidate,
                        "reason": mode_reason, "validation_result": "rejected_mode"})
            return rec
        if not action_ok:
            rec.update({"decision": "ACTION_REJECTED", "rejected_action": candidate,
                        "target": target, "reason": action_reason,
                        "validation_result": "rejected_action"})
            return rec
        if not target_ok:
            rec.update({"decision": "ACTION_REJECTED", "rejected_action": candidate,
                        "target": target, "reason": target_reason,
                        "validation_result": "rejected_target"})
            return rec

        if candidate == "NOTIFY_OPERATOR":
            intended = "notify operator console of sustained elevated RAN load (advisory, no control-plane change)"
            reason = "sustained_elevated_load"
        else:
            intended = (f"advisory to reduce offered application traffic to cap_mbps={params.get('cap_mbps')} "
                        "to lower PRB utilisation and RLC delay (no control-plane change)")
            reason = "sustained_high_load"
        rec.update({
            "decision": "ACTION_SELECTED",
            "selected_action": candidate,
            "target": target,
            "parameters": params_to_string(params),
            "validation_result": f"valid:mode={self.mode},action={candidate},target=valid,params=in_range",
            "intended_effect": intended,
            "execution_result": "dry_run: recommendation logged; no control request sent; no relay executed",
            "control_request_sent": "false",
            "reason": reason,
        })
        self.last_action_ts = ts
        self.last_action = candidate
        self.actions_selected += 1
        return rec


def load_meta(path):
    try:
        with open(path) as fh:
            return json.load(fh)
    except Exception:
        return {}


def last_output_seq(path):
    if not os.path.exists(path) or os.path.getsize(path) == 0:
        return 0
    last = 0
    try:
        with open(path, newline="") as fh:
            for row in csv.DictReader(fh):
                try:
                    last = max(last, int(row.get("source_seq", "0")))
                except ValueError:
                    pass
    except OSError:
        return 0
    return last


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs-dir", default="/runs")
    ap.add_argument("--run-id", required=True)
    ap.add_argument("--mode", default=DEFAULT_MODE)
    ap.add_argument("--stability", type=int, default=STABILITY_SAMPLES)
    ap.add_argument("--cooldown-ms", type=int, default=COOLDOWN_MS)
    ap.add_argument("--follow", action="store_true")
    args = ap.parse_args()

    run_dir = os.path.join(args.runs_dir, args.run_id)
    input_path = os.path.join(run_dir, "edge_ai.csv")
    output_path = os.path.join(run_dir, "rm_decisions.csv")
    meta_path = os.path.join(run_dir, "meta.json")
    os.makedirs(run_dir, exist_ok=True)

    resume_seq = last_output_seq(output_path)
    append = os.path.exists(output_path) and os.path.getsize(output_path) > 0
    out_fh = open(output_path, "a", newline="")
    writer = csv.DictWriter(out_fh, fieldnames=OUTPUT_FIELDS)
    if not append:
        writer.writeheader()
        out_fh.flush()
    policy = ResourcePolicy(mode=args.mode, stability=args.stability, cooldown_ms=args.cooldown_ms)
    meta = load_meta(meta_path)
    stats = {"written": 0, "invalid": 0, "selected": 0, "rejected": 0}
    mode_ok, mode_reason = validate_mode(args.mode)
    print(f"RM start run={args.run_id} policy={POLICY_VERSION} mode={args.mode} "
          f"mode_valid={mode_ok}:{mode_reason} stability={args.stability} cooldown_ms={args.cooldown_ms} "
          f"rc_action_catalog=unvalidated input={input_path} output={output_path} resume_seq={resume_seq}",
          flush=True)
    if not mode_ok:
        print(f"RM ERROR: mode {args.mode} is not enabled: {mode_reason}", flush=True)
        # still log decisions as rejected records? Exit non-zero for safety.
        sys.exit(2)

    if args.follow:
        while not os.path.exists(input_path) and not STOP:
            time.sleep(0.25)

    in_fh = None
    header = None
    while True:
        if in_fh is None:
            if not os.path.exists(input_path):
                if not args.follow or STOP:
                    break
                time.sleep(0.25)
                continue
            in_fh = open(input_path, newline="")
            header_line = in_fh.readline()
            if not header_line or not header_line.endswith("\n"):
                in_fh.close()
                in_fh = None
                if not args.follow or STOP:
                    break
                time.sleep(0.25)
                continue
            header = next(csv.reader([header_line]))
            if header != INPUT_FIELDS:
                print(f"RM ERROR: unexpected Edge-AI header {header}", flush=True)
                sys.exit(2)
            print(f"RM input header OK ({len(header)} columns)", flush=True)
        pos = in_fh.tell()
        line = in_fh.readline()
        if not line:
            if not args.follow or STOP:
                break
            in_fh.seek(pos)
            time.sleep(0.25)
            continue
        if not line.endswith("\n"):
            if args.follow and not STOP:
                in_fh.seek(pos)
                time.sleep(0.25)
                continue
            break
        fields = next(csv.reader([line]))
        if len(fields) != len(header):
            stats["invalid"] += 1
            continue
        row = dict(zip(header, fields))
        if row.get("run_id") != args.run_id or row.get("model_version") != "rules-v1":
            stats["invalid"] += 1
            continue
        if state_level(row.get("state", "")) < 0:
            stats["invalid"] += 1
            continue
        try:
            seq = int(row["source_seq"])
            int(row["source_timestamp_unix_ms"])
        except (ValueError, KeyError):
            stats["invalid"] += 1
            continue
        if seq <= resume_seq:
            continue
        if not meta:
            meta = load_meta(meta_path)
        rec = policy.step(row, meta)
        writer.writerow(rec)
        out_fh.flush()
        stats["written"] += 1
        if rec["decision"] == "ACTION_SELECTED":
            stats["selected"] += 1
        elif rec["decision"] == "ACTION_REJECTED":
            stats["rejected"] += 1

    if in_fh is not None:
        in_fh.close()
    out_fh.close()
    print(f"RM stop run={args.run_id} written={stats['written']} selected={stats['selected']} "
          f"rejected={stats['rejected']} invalid={stats['invalid']} actions={policy.actions_selected} "
          f"control_request_sent=false", flush=True)


if __name__ == "__main__":
    main()
