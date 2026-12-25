#!/usr/bin/env bash
# =============================================================================
# A10 — traffic classification and SDN policy gate (Scenario A gate 10).
#
# Starts the classifier controller app (classify_policy.py, bind-mounted into
# the pinned OS-Ken image), runs the three ground-truth classes (ICMP, UDP,
# TCP) through the reference topology, records decisions, flow tables and
# bounded pcaps, then validates the classification and policy evidence.
# Writes results/a10-classification.txt and restores the standard controller.
#
# Must run as root:  sudo ./verify-a10.sh
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/a10-classification.txt"
EXP_ROOT="$ROOT/scenario-a-sdn/experiments"
EXPERIMENT="$HERE/measurement/run_classification.py"
CHECK="$HERE/scripts/a10_check.py"
UP="$HERE/scripts/up-controller.sh"
mkdir -p "$ROOT/results" "$EXP_ROOT"

if [[ $(id -u) -ne 0 ]]; then
    echo "[a10] must run as root: sudo $0" >&2
    exit 2
fi

restore_controller() {
    # Best-effort restore of the standard learning-switch controller.
    "$UP" >/dev/null 2>&1 || true
}
trap restore_controller EXIT

printf '# A10 — traffic classification and differentiated SDN policy\n# generated: %s\n# host: %s\n\n' \
    "$(date -Is)" "$(hostname)" > "$OUT"

echo "[a10] starting controller app classify_policy.py" | tee -a "$OUT"
"$UP" --app classify_policy.py 2>&1 | tee -a "$OUT"
rc=${PIPESTATUS[0]}
if [[ $rc -ne 0 ]]; then
    printf '\n### verdict\nA10 FAIL (controller start failed rc=%s)\n' "$rc" | tee -a "$OUT"
    exit 1
fi

RUN="$EXP_ROOT/$(date +%Y%m%dT%H%M%S)_a10_classification"
echo "[a10] experiment directory: $RUN" | tee -a "$OUT"
/usr/bin/python3 "$EXPERIMENT" --out "$RUN" 2>&1 | tee -a "$OUT"
rc=${PIPESTATUS[0]}
if [[ $rc -ne 0 ]]; then
    printf '\n### verdict\nA10 FAIL (classification experiment failed rc=%s)\n' "$rc" | tee -a "$OUT"
    exit 1
fi

printf '\n### checks\n' | tee -a "$OUT"
/usr/bin/python3 "$CHECK" "$RUN" 2>&1 | tee -a "$OUT"
exit "${PIPESTATUS[0]}"
