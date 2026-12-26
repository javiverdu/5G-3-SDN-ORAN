#!/usr/bin/env python3
"""Edge-AI xApp for Project 3 Scenario B (application-level CSV consumer).

Data exchange contract
----------------------
Input : consolidated KPM CSV produced by the KPM xApp (B7), path
        /runs/<run_id>/kpm.csv. Header:
        run_id,timestamp_unix_ms,seq,granularity_ms,names_source,
        DRB.UEThpDl[kbps],DRB.UEThpUl[kbps],RRU.PrbTotDl[%],RRU.PrbTotUl[%],
        DRB.RlcSduDelayDl[0.1ms]
        Update frequency: one row per KPM indication (~1000 ms reporting
        interval). Timestamps are Unix epoch milliseconds (receiver time of the
        indication). Missing values are the literal string 'unavailable'.
Output: /runs/<run_id>/edge_ai.csv, one analysis row per valid KPM row, with
        analysis_timestamp_unix_ms, source timestamp/seq, state, load_score,
        condition_persistence, raw and moving-average values and trends.

The xApp polls the CSV as an external application (no shared memory with the
KPM xApp). It follows the file in append mode, discards duplicate seq values,
skips incomplete trailing lines, ignores rows with missing/invalid
throughput/PRB fields, and resumes after a restart by skipping seq values
already present in its output.

Rule-based baseline (model_version=rules-v1)
-------------------------------------------
Transparent deterministic rules over moving averages (W=5, ~5 s). Throughput
alone never classifies congestion: states are driven by RLC PRB utilisation
and, when available, RLC SDU delay. Thresholds are recorded in the constants
below and justified in TODO.md / docs/verification.md from controlled runs.
"""

import argparse
import csv
import math
import os
import signal
import sys
import time

MODEL_VERSION = "rules-v1"
WINDOW = 5

# Rule thresholds (calibrated from B8/B10 experimental observations).
# Observed with the pinned OCUDU/srsUE lab:
#   idle: 0 kbps, PRB 0 %, delay unavailable
#   ping ~1.4 Mbps: PRB 3-5 %, delay 11-14 (1.1-1.4 ms)
#   DL iperf3 5 Mbps: PRB 17 %, delay ~10 (1.0 ms), 5.5 Mbps achieved
#   UL iperf3 5 Mbps: PRB 15 %, delay unavailable (metric is DL RLC delay)
#   UL iperf3 12 Mbps: PRB 34 %, 13.2 Mbps achieved
#   DL iperf3 12 Mbps: PRB 40 %, delay rising 9 ms -> 116 ms (queue building)
#   UL iperf3 18 Mbps: PRB 51 %, 19.8 Mbps achieved
#   DL iperf3 18 Mbps: offered > cell capacity, PRB 40 %, delay up to 1600 ms
# So: normal < 20 % PRB and < 20 ms delay; elevated >= 20 % PRB or >= 20 ms;
# high >= 40 % PRB or >= 50 ms delay (throughput alone never classifies load).
IDLE_THP_KBPS = 150.0
ELEVATED_PRB_PCT = 20.0
HIGH_PRB_PCT = 40.0
ELEVATED_DELAY_01MS = 200.0   # 20 ms in OCUDU's 0.1 ms unit
HIGH_DELAY_01MS = 500.0       # 50 ms in OCUDU's 0.1 ms unit
LOAD_REFERENCE_PRB_PCT = 50.0

INPUT_COLS = {
    "dl_thp": "DRB.UEThpDl[kbps]",
    "ul_thp": "DRB.UEThpUl[kbps]",
    "dl_prb": "RRU.PrbTotDl[%]",
    "ul_prb": "RRU.PrbTotUl[%]",
    "delay": "DRB.RlcSduDelayDl[0.1ms]",
}
OUTPUT_FIELDS = [
    "run_id", "analysis_timestamp_unix_ms", "source_timestamp_unix_ms",
    "source_seq", "model_version", "state", "load_score",
    "condition_persistence", "dl_thp_kbps", "ul_thp_kbps", "dl_prb_pct",
    "ul_prb_pct", "rlc_delay_01ms", "ma5_dl_thp_kbps", "ma5_ul_thp_kbps",
    "ma5_dl_prb_pct", "ma5_ul_prb_pct", "ma5_rlc_delay_01ms",
    "trend_dl_thp_kbps_per_s", "trend_ul_thp_kbps_per_s",
    "trend_dl_prb_pct_per_s", "trend_rlc_delay_01ms_per_s", "rule_reason",
]

STOP = False


def _sig(signum, _frame):
    global STOP
    STOP = True


signal.signal(signal.SIGTERM, _sig)
signal.signal(signal.SIGINT, _sig)


def parse_num(text):
    if text is None:
        return None
    text = text.strip()
    if text == "" or text.lower() in ("unavailable", "na", "nan"):
        return None
    try:
        v = float(text)
    except ValueError:
        return None
    if math.isnan(v) or math.isinf(v):
        return None
    return v


def fmt(v, nd=3):
    if v is None:
        return "unavailable"
    return f"{v:.{nd}f}"


def ma(values, idx, window):
    vals = [v for v in values[-window:] if v is not None]
    if not vals:
        return None
    return sum(vals) / len(vals)


def slope(values, timestamps_ms, window):
    pts = [(t, v) for t, v in zip(timestamps_ms[-window:], values[-window:]) if v is not None]
    if len(pts) < 2:
        return None
    t0 = pts[0][0]
    xs = [(t - t0) / 1000.0 for t, _ in pts]
    ys = [v for _, v in pts]
    n = len(xs)
    mx = sum(xs) / n
    my = sum(ys) / n
    den = sum((x - mx) ** 2 for x in xs)
    if den == 0:
        return None
    return sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / den


def classify(ma_dl_thp, ma_ul_thp, ma_dl_prb, ma_ul_prb, ma_delay):
    """Return (state, reason). Missing delay is allowed (idle/traffic can lack it)."""
    dl_thp = ma_dl_thp if ma_dl_thp is not None else 0.0
    ul_thp = ma_ul_thp if ma_ul_thp is not None else 0.0
    prb_dl = ma_dl_prb if ma_dl_prb is not None else 0.0
    prb_ul = ma_ul_prb if ma_ul_prb is not None else 0.0
    prb_max = max(prb_dl, prb_ul)
    if dl_thp < IDLE_THP_KBPS and ul_thp < IDLE_THP_KBPS and prb_max <= 0:
        return "IDLE", (f"idle:thp_dl_ma={dl_thp:.1f}<{IDLE_THP_KBPS:.0f};"
                        f"thp_ul_ma={ul_thp:.1f}<{IDLE_THP_KBPS:.0f};prb_ma={prb_max:.1f}<=0")
    high_prb = prb_max >= HIGH_PRB_PCT
    high_delay = ma_delay is not None and ma_delay >= HIGH_DELAY_01MS
    if high_prb or high_delay:
        return "HIGH_LOAD", (f"high:prb_ma={prb_max:.1f} (thr {HIGH_PRB_PCT:.0f});"
                             f"delay_ma={fmt(ma_delay, 1)} (thr {HIGH_DELAY_01MS:.0f})")
    if prb_max >= ELEVATED_PRB_PCT or (ma_delay is not None and ma_delay >= ELEVATED_DELAY_01MS):
        return "ELEVATED", (f"elevated:prb_ma={prb_max:.1f} (thr {ELEVATED_PRB_PCT:.0f});"
                            f"delay_ma={fmt(ma_delay, 1)} (thr {ELEVATED_DELAY_01MS:.0f})")
    return "NORMAL", (f"normal:prb_ma={prb_max:.1f}<{ELEVATED_PRB_PCT:.0f};"
                      f"delay_ma={fmt(ma_delay, 1)}<{ELEVATED_DELAY_01MS:.0f}")


def state_of_row(r):
    return classify(r["dl_thp"], r["ul_thp"], r["dl_prb"], r["ul_prb"], r["delay"])[0]


def last_output_seq(path):
    if not os.path.exists(path) or os.path.getsize(path) == 0:
        return 0
    last = 0
    try:
        with open(path, newline="") as fh:
            rd = csv.DictReader(fh)
            for row in rd:
                try:
                    last = max(last, int(row.get("source_seq", "0")))
                except ValueError:
                    pass
    except OSError:
        return 0
    return last


def process_row(row, run_id, out_fh, writer, history, timestamps, stats):
    seq = int(row["seq"])
    ts = int(row["timestamp_unix_ms"])
    if seq <= stats["last_seq"]:
        stats["duplicates"] += 1
        return
    stats["last_seq"] = seq
    cur = {
        "dl_thp": parse_num(row.get(INPUT_COLS["dl_thp"])),
        "ul_thp": parse_num(row.get(INPUT_COLS["ul_thp"])),
        "dl_prb": parse_num(row.get(INPUT_COLS["dl_prb"])),
        "ul_prb": parse_num(row.get(INPUT_COLS["ul_prb"])),
        "delay": parse_num(row.get(INPUT_COLS["delay"])),
    }
    # Require the four rates/PRB fields; RLC delay is optional (can be unavailable).
    if any(cur[k] is None for k in ("dl_thp", "ul_thp", "dl_prb", "ul_prb")):
        stats["invalid"] += 1
        return
    if timestamps and ts <= timestamps[-1]:
        stats["invalid"] += 1
        return
    history.append(cur)
    timestamps.append(ts)
    if len(history) > WINDOW:
        history.pop(0)
        timestamps.pop(0)
    feats = {k: ma([h[k] for h in history], i, WINDOW) for i, k in enumerate(("dl_thp", "ul_thp", "dl_prb", "ul_prb", "delay"))}
    state, reason = classify(feats["dl_thp"], feats["ul_thp"], feats["dl_prb"], feats["ul_prb"], feats["delay"])
    # Persistence: fraction of window rows whose instantaneous rule gives the same state.
    same = sum(1 for h in history if state_of_row(h) == state)
    persistence = same / len(history)
    prb_ref = max(feats["dl_prb"] or 0.0, feats["ul_prb"] or 0.0)
    load_score = max(0.0, min(1.0, prb_ref / LOAD_REFERENCE_PRB_PCT))
    now_ms = int(time.time() * 1000)
    writer.writerow({
        "run_id": run_id,
        "analysis_timestamp_unix_ms": now_ms,
        "source_timestamp_unix_ms": ts,
        "source_seq": seq,
        "model_version": MODEL_VERSION,
        "state": state,
        "load_score": f"{load_score:.3f}",
        "condition_persistence": f"{persistence:.3f}",
        "dl_thp_kbps": fmt(cur["dl_thp"]),
        "ul_thp_kbps": fmt(cur["ul_thp"]),
        "dl_prb_pct": fmt(cur["dl_prb"], 0),
        "ul_prb_pct": fmt(cur["ul_prb"], 0),
        "rlc_delay_01ms": fmt(cur["delay"]),
        "ma5_dl_thp_kbps": fmt(feats["dl_thp"]),
        "ma5_ul_thp_kbps": fmt(feats["ul_thp"]),
        "ma5_dl_prb_pct": fmt(feats["dl_prb"], 1),
        "ma5_ul_prb_pct": fmt(feats["ul_prb"], 1),
        "ma5_rlc_delay_01ms": fmt(feats["delay"]),
        "trend_dl_thp_kbps_per_s": fmt(slope([h["dl_thp"] for h in history], timestamps, WINDOW)),
        "trend_ul_thp_kbps_per_s": fmt(slope([h["ul_thp"] for h in history], timestamps, WINDOW)),
        "trend_dl_prb_pct_per_s": fmt(slope([h["dl_prb"] for h in history], timestamps, WINDOW)),
        "trend_rlc_delay_01ms_per_s": fmt(slope([h["delay"] for h in history], timestamps, WINDOW)),
        "rule_reason": reason,
    })
    out_fh.flush()
    stats["written"] += 1
    stats["states"][state] = stats["states"].get(state, 0) + 1


def main():
    global STOP
    ap = argparse.ArgumentParser()
    ap.add_argument("--input", required=True)
    ap.add_argument("--output", required=True)
    ap.add_argument("--run-id", required=True)
    ap.add_argument("--window", type=int, default=WINDOW)
    ap.add_argument("--follow", action="store_true")
    args = ap.parse_args()

    os.makedirs(os.path.dirname(args.output) or ".", exist_ok=True)
    stats = {"last_seq": last_output_seq(args.output), "duplicates": 0, "invalid": 0, "written": 0, "states": {}}
    history, timestamps = [], []
    write_header = not (os.path.exists(args.output) and os.path.getsize(args.output) > 0)
    out_fh = open(args.output, "a", newline="")
    writer = csv.DictWriter(out_fh, fieldnames=OUTPUT_FIELDS)
    if write_header:
        writer.writeheader()
        out_fh.flush()

    # Skip rows already covered by an earlier run of this analyzer.
    resume_seq = stats["last_seq"]
    print(f"EDGE_AI start run={args.run_id} model={MODEL_VERSION} window={args.window} "
          f"input={args.input} output={args.output} resume_seq={resume_seq} follow={args.follow}", flush=True)

    if args.follow:
        while True:
            if os.path.exists(args.input):
                break
            if STOP:
                break
            time.sleep(0.25)

    in_fh = None
    header = None
    while True:
        if in_fh is None:
            if not os.path.exists(args.input):
                if not args.follow or STOP:
                    break
                time.sleep(0.25)
                continue
            in_fh = open(args.input, newline="")
            header_line = in_fh.readline()
            if not header_line or not header_line.endswith("\n"):
                in_fh.close()
                in_fh = None
                if not args.follow or STOP:
                    break
                time.sleep(0.25)
                continue
            header = next(csv.reader([header_line]))
            expected = ["run_id", "timestamp_unix_ms", "seq", "granularity_ms", "names_source"] + list(INPUT_COLS.values())
            if header != expected:
                print(f"EDGE_AI ERROR: unexpected input header {header}", flush=True)
                sys.exit(2)
            print(f"EDGE_AI input header OK ({len(header)} columns)", flush=True)
        pos = in_fh.tell()
        line = in_fh.readline()
        if not line:
            if not args.follow or STOP:
                break
            in_fh.seek(pos)
            time.sleep(0.25)
            continue
        if not line.endswith("\n"):
            # incomplete trailing line: wait for the writer to finish it
            if args.follow and not STOP:
                in_fh.seek(pos)
                time.sleep(0.25)
                continue
            break
        row = dict(zip(header, next(csv.reader([line]))))
        if row.get("run_id") != args.run_id:
            stats["invalid"] += 1
            continue
        if row.get("granularity_ms") != "1000":
            stats["invalid"] += 1
            continue
        if int(row.get("seq", "0")) <= resume_seq:
            continue
        process_row(row, args.run_id, out_fh, writer, history, timestamps, stats)
        # keep history warm from resumed rows? on restart, history starts fresh

    if in_fh is not None:
        in_fh.close()
    out_fh.close()
    print(f"EDGE_AI stop run={args.run_id} written={stats['written']} "
          f"duplicates={stats['duplicates']} invalid={stats['invalid']} states={stats['states']}", flush=True)


if __name__ == "__main__":
    main()
