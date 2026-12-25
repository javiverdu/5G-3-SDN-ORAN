#!/usr/bin/env bash
# =============================================================================
# A9 — automated analysis gate (Scenario A gate 9).
#
# Runs the reusable analyser on the latest observability run record (or the
# directory passed as $1), writes the CSV and human report under results/,
# checks the analyser is idempotent on the same record and verifies that the
# emitted numbers reproduce the record from its files alone.
#
# Runs without sudo (analysis only):  ./verify-a9.sh [RUN_DIR]
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/a9-analysis.txt"
CSV="$ROOT/results/a9-metrics.csv"
ANALYSER="$HERE/measurement/analyze_experiment.py"
CHECK="$HERE/scripts/a9_check.py"
EXPERIMENTS="$ROOT/scenario-a-sdn/experiments"
mkdir -p "$ROOT/results"

RUN="${1:-}"
if [[ -z "$RUN" ]]; then
    RUN=$(PYTHONDONTWRITEBYTECODE=1 /usr/bin/python3 - "$EXPERIMENTS" <<'PY'
import glob, json, os, sys
candidates = []
for directory in glob.glob(os.path.join(sys.argv[1], '*')):
    path = os.path.join(directory, 'result.json')
    if not os.path.isfile(path):
        continue
    try:
        with open(path) as handle:
            record = json.load(handle)
    except Exception:
        continue
    if record.get('observability'):
        candidates.append((os.path.getmtime(path), directory))
print(max(candidates)[1] if candidates else '')
PY
)
fi

if [[ -z "$RUN" || ! -f "$RUN/result.json" ]]; then
    echo "[a9] no observability run directory found (pass RUN_DIR explicitly)" >&2
    exit 2
fi

TMPDIR_A9=$(mktemp -d)
trap 'rm -rf "$TMPDIR_A9"' EXIT
REPORT_TMP="$TMPDIR_A9/report.txt"

printf '# A9 — automated analysis of an Experiment record\n# generated: %s\n# host: %s\n# run: %s\n\n' \
    "$(date -Is)" "$(hostname)" "$RUN" > "$OUT"

/usr/bin/python3 "$ANALYSER" "$RUN" --csv "$CSV" --report "$REPORT_TMP" > "$TMPDIR_A9/analyser.log" 2>&1
rc=$?
if [[ $rc -ne 0 ]]; then
    cat "$TMPDIR_A9/analyser.log" | tee -a "$OUT"
    printf '\n### verdict\nA9 FAIL (analyser failed rc=%s)\n' "$rc" | tee -a "$OUT"
    exit 1
fi
cat "$REPORT_TMP" >> "$OUT"

/usr/bin/python3 "$ANALYSER" "$RUN" --csv "$TMPDIR_A9/metrics2.csv" --report "$TMPDIR_A9/report2.txt" >/dev/null
if cmp -s "$CSV" "$TMPDIR_A9/metrics2.csv" && cmp -s "$REPORT_TMP" "$TMPDIR_A9/report2.txt"; then
    printf '[a9] idempotent analysis: second run is byte-identical\n\n' | tee -a "$OUT"
else
    printf '[FAIL] second analysis run differs from the first\n\n' | tee -a "$OUT"
fi

printf '\n### checks\n' | tee -a "$OUT"
/usr/bin/python3 "$CHECK" "$RUN" "$CSV" "$OUT" 2>&1 | tee -a "$OUT"
exit "${PIPESTATUS[0]}"
