#!/usr/bin/env python3
"""Self-tests for Edge-AI rules-v1 and CSV exchange (no lab required)."""
import csv
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import edge_ai  # noqa: E402

PASS = 0


def check(cond, msg):
    global PASS
    if not cond:
        print(f"EDGE_AI SELFTEST FAIL: {msg}")
        sys.exit(1)
    PASS += 1


# parse_num / fmt semantics
check(edge_ai.parse_num("unavailable") is None, "unavailable is missing")
check(edge_ai.parse_num("NA") is None and edge_ai.parse_num("") is None, "NA/empty is missing")
check(edge_ai.parse_num("nan") is None and edge_ai.parse_num("inf") is None, "nan/inf rejected")
check(edge_ai.parse_num(" 12.5 ") == 12.5, "numeric parse trims")
check(edge_ai.fmt(None) == "unavailable" and edge_ai.fmt(1.2345, 2) == "1.23", "fmt")

# moving average and slope
vals = [0.0, None, 10.0, 20.0]
check(edge_ai.ma(vals, 0, 5) == 10.0, "ma skips missing values")
check(edge_ai.slope([0.0, 10.0, 20.0], [0, 1000, 2000], 5) == 10.0, "slope per second")

# transparent state rules
cases = [
    ((0.0, 0.0, 0.0, 0.0, None), "IDLE", "idle"),
    ((1400.0, 1400.0, 4.0, 3.0, 12.0), "NORMAL", "low ping"),
    ((5000.0, 4000.0, 22.0, 10.0, None), "ELEVATED", "prb elevated"),
    ((5000.0, 4000.0, 10.0, 10.0, 210.0), "ELEVATED", "delay elevated"),
    ((10000.0, 0.0, 40.0, 0.0, None), "HIGH_LOAD", "prb high"),
    ((5000.0, 0.0, 25.0, 0.0, 520.0), "HIGH_LOAD", "delay high"),
    ((20000.0, 0.0, 0.0, 0.0, 10.0), "NORMAL", "throughput alone is not congestion"),
]
for args, want, label in cases:
    got, reason = edge_ai.classify(*args)
    check(got == want and reason, f"classify {label}: {got} != {want}")

# end-to-end CLI exchange: 5 idle + 5 elevated + 5 high rows, one duplicate seq
header = [
    "run_id", "timestamp_unix_ms", "seq", "granularity_ms", "names_source",
    "DRB.UEThpDl[kbps]", "DRB.UEThpUl[kbps]", "RRU.PrbTotDl[%]",
    "RRU.PrbTotUl[%]", "DRB.RlcSduDelayDl[0.1ms]",
]
rows = []
seq = 0
ts = 1790000000000
for _ in range(5):
    seq += 1; ts += 1000
    rows.append(["testrun", ts, seq, 1000, "indication", "0", "0", "0", "0", "unavailable"])
for _ in range(5):
    seq += 1; ts += 1000
    rows.append(["testrun", ts, seq, 1000, "indication", "5000", "5000", "30", "30", "unavailable"])
for _ in range(5):
    seq += 1; ts += 1000
    rows.append(["testrun", ts, seq, 1000, "indication", "12000", "0", "50", "0", "600.0"])
rows.insert(8, list(rows[7]))  # duplicate seq must be skipped
with tempfile.TemporaryDirectory() as d:
    kpm = os.path.join(d, "kpm.csv")
    out = os.path.join(d, "edge_ai.csv")
    with open(kpm, "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(header)
        w.writerows(rows)
    cmd = [sys.executable, os.path.join(HERE, "edge_ai.py"), "--input", kpm,
           "--output", out, "--run-id", "testrun"]
    res = subprocess.run(cmd, capture_output=True, text=True)
    check(res.returncode == 0, f"edge_ai CLI exit {res.returncode}: {res.stderr}")
    out_rows = list(csv.DictReader(open(out, newline="")))
    check(len(out_rows) == 15, f"expected 15 output rows after duplicate skip, got {len(out_rows)}")
    check([int(r["source_seq"]) for r in out_rows] == list(range(1, 16)), "seq strictly 1..15")
    check(all(r["run_id"] == "testrun" and r["model_version"] == "rules-v1" for r in out_rows), "run/model fields")
    check(out_rows[4]["state"] == "IDLE" and out_rows[4]["rlc_delay_01ms"] == "unavailable", "idle rows")
    check(out_rows[9]["state"] == "ELEVATED", f"elevated steady state: {out_rows[9]['state']}")
    check(out_rows[14]["state"] == "HIGH_LOAD" and out_rows[14]["ma5_rlc_delay_01ms"] != "unavailable", "high steady state")
    # resume: a second invocation must not duplicate existing source_seq values
    res2 = subprocess.run(cmd, capture_output=True, text=True)
    check(res2.returncode == 0, "edge_ai CLI resume exit")
    check(len(list(csv.DictReader(open(out, newline="")))) == 15, "resume skips already-written seqs")

print(f"EDGE_AI SELFTEST PASS: {PASS} assertions; model={edge_ai.MODEL_VERSION}")
