#!/usr/bin/env python3
"""Self-tests for the Resource-Management policy rm-rules-v1 (B9)."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import resource_mgmt as rm  # noqa: E402

PASS = 0


def check(cond, msg):
    global PASS
    if not cond:
        print(f"SELFTEST FAIL: {msg}")
        sys.exit(1)
    PASS += 1


def row(seq, ts, state, dl=0.0, ul=0.0):
    return {
        "run_id": "selftest", "analysis_timestamp_unix_ms": str(ts),
        "source_timestamp_unix_ms": str(ts), "source_seq": str(seq),
        "model_version": "rules-v1", "state": state, "load_score": "0.5",
        "condition_persistence": "1.0", "dl_thp_kbps": f"{dl:.1f}",
        "ul_thp_kbps": f"{ul:.1f}", "dl_prb_pct": "20", "ul_prb_pct": "10",
        "rlc_delay_01ms": "unavailable", "ma5_dl_thp_kbps": f"{dl:.1f}",
        "ma5_ul_thp_kbps": f"{ul:.1f}", "ma5_dl_prb_pct": "20",
        "ma5_ul_prb_pct": "10", "ma5_rlc_delay_01ms": "unavailable",
        "trend_dl_thp_kbps_per_s": "0", "trend_ul_thp_kbps_per_s": "0",
        "trend_dl_prb_pct_per_s": "0", "trend_rlc_delay_01ms_per_s": "unavailable",
        "rule_reason": "selftest",
    }


meta = {"ue_context": {"ue_ip": "10.45.0.6"}}

# 1. idle/normal -> NO_ACTION
p = rm.ResourcePolicy()
r = p.step(row(1, 1000, "IDLE"), meta)
check(r["decision"] == "NO_ACTION" and r["selected_action"] == "NO_ACTION", "idle NO_ACTION")
check(r["control_request_sent"] == "false", "control_request_sent false on idle")
r = p.step(row(2, 2000, "NORMAL"), meta)
check(r["decision"] == "NO_ACTION", "normal NO_ACTION")

# 2. stability window: two ELEVATED rejected, third selected NOTIFY_OPERATOR
r1 = p.step(row(3, 3000, "ELEVATED"), meta)
r2 = p.step(row(4, 4000, "ELEVATED"), meta)
check(r1["decision"] == "ACTION_REJECTED" and "stability_not_met" in r1["reason"], "ELEVATED 1 stability rejected")
check(r2["decision"] == "ACTION_REJECTED" and "stability_not_met" in r2["reason"], "ELEVATED 2 stability rejected")
r3 = p.step(row(5, 5000, "ELEVATED"), meta)
check(r3["decision"] == "ACTION_SELECTED" and r3["selected_action"] == "NOTIFY_OPERATOR", "ELEVATED 3 selects NOTIFY_OPERATOR")
check(r3["validation_result"].startswith("valid:"), "NOTIFY validation valid")
check(r3["control_request_sent"] == "false" and "no control request sent" in r3["execution_result"], "NOTIFY dry-run no control")

# 3. cooldown: HIGH_LOAD within 8 s rejected, after cooldown selected APP_RATE_REDUCTION
r4 = p.step(row(6, 6000, "HIGH_LOAD", dl=12000.0), meta)
check(r4["decision"] == "ACTION_REJECTED" and "cooldown_active" in r4["reason"], "cooldown rejects immediate HIGH_LOAD")
check(r4["rejected_action"] == "APP_RATE_REDUCTION", "rejected candidate recorded")
r5 = p.step(row(7, 13000, "HIGH_LOAD", dl=12000.0), meta)
check(r5["decision"] == "ACTION_SELECTED" and r5["selected_action"] == "APP_RATE_REDUCTION", "after cooldown selects APP_RATE_REDUCTION")
cap = rm.parse_float(dict(kv.split("=", 1) for kv in r5["parameters"].split(";")).get("cap_mbps"))
check(cap is not None and rm.CAP_MIN_MBPS <= cap <= rm.CAP_MAX_MBPS, "cap_mbps bounded")
check(r5["target"].startswith("application:ue-data-flow@10.45.0.6"), "target includes validated UE IP")
check(r5["control_request_sent"] == "false", "APP_RATE_REDUCTION control_request_sent false")

# 4. stability resets after normal row
p2 = rm.ResourcePolicy()
p2.step(row(1, 1000, "HIGH_LOAD"), meta)
p2.step(row(2, 2000, "NORMAL"), meta)
r = p2.step(row(3, 3000, "HIGH_LOAD"), meta)
check(r["decision"] == "ACTION_REJECTED" and "stability_not_met" in r["reason"], "streak resets on normal")

# 5. parameter and target validation bounds
ok, why = rm.validate_action("APP_RATE_REDUCTION", {"cap_mbps": "0.5"})
check(not ok and "out_of_range" in why, "cap below min rejected")
ok, why = rm.validate_action("APP_RATE_REDUCTION", {"cap_mbps": "20"})
check(not ok and "out_of_range" in why, "cap above max rejected")
ok, why = rm.validate_action("APP_RATE_REDUCTION", {"cap_mbps": "5.0"})
check(ok, "cap in range accepted")
ok, _ = rm.validate_target("")
check(not ok, "empty target rejected")
ok, _ = rm.validate_target("bad target")
check(not ok, "malformed target rejected")
ok, _ = rm.validate_target("application:ue-data-flow@10.45.0.6")
check(ok, "valid target accepted")

# 6. E2SM-RC catalog is unvalidated and cannot be selected; non-DRY_RUN modes rejected
check(rm.ACTIONS["E2SM_RC_STYLE2_QOS"]["validated"] is False, "RC action explicitly unvalidated")
ok, why = rm.validate_action("E2SM_RC_STYLE2_QOS", {})
check(not ok and "rc_action_not_validated" in why, "RC action rejected as unvalidated")
ok, why = rm.validate_mode("DRY_RUN")
check(ok, "DRY_RUN mode accepted")
ok, why = rm.validate_mode("ACTIVE_RC")
check(not ok and "mode_not_enabled" in why, "ACTIVE_RC mode rejected")
check(rm.candidate_for("ELEVATED") == "NOTIFY_OPERATOR" and rm.candidate_for("HIGH_LOAD") == "APP_RATE_REDUCTION", "two distinct application actions selected by policy")

print(f"SELFTEST PASS: {PASS} assertions; policy={rm.POLICY_VERSION} mode=DRY_RUN rc_action=unvalidated")
