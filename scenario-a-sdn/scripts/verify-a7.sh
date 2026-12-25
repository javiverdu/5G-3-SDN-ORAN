#!/usr/bin/env bash
# =============================================================================
# A7 — controlled traffic characterisation gate (Scenario A gate 7).
#
# Runs the TCP/UDP 50-80-100 Mbit/s matrix h1 -> h4 through the reference
# topology and controller, then checks the experiment records and the
# reference shape. Writes results/a7-traffic.txt.
#
# Must run as root:  sudo ./verify-a7.sh
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/a7-traffic.txt"
MANIFEST="$ROOT/scenario-a-sdn/experiments/.a7-manifest.$$"
EXPERIMENT="$HERE/measurement/experiment.sh"
CHECK="$HERE/scripts/a7_check.py"
mkdir -p "$ROOT/results" "$ROOT/scenario-a-sdn/experiments"

if [[ $(id -u) -ne 0 ]]; then
    echo "[a7] must run as root: sudo $0" >&2
    exit 2
fi

if [[ $(docker inspect -f '{{.State.Running}}' scenario-a-osken 2>/dev/null) != "true" ]]; then
    echo "[a7] controller container scenario-a-osken is not running" >&2
    echo "[a7] run ./scenario-a-sdn/scripts/up-controller.sh first" >&2
    exit 2
fi

trap 'rm -f "$MANIFEST"' EXIT

printf '# A7 — controlled traffic characterisation (TCP/UDP 50/80/100 Mbit/s)\n# generated: %s\n# host: %s\n\n' \
    "$(date -Is)" "$(hostname)" > "$OUT"

"$EXPERIMENT" --duration 10 --manifest "$MANIFEST" 50 80 100 2>&1 | tee -a "$OUT"
rc=${PIPESTATUS[0]}
if [[ $rc -ne 0 ]]; then
    echo "[a7] experiment matrix failed (rc=$rc)" | tee -a "$OUT"
    printf '\n### verdict\nA7 FAIL (experiment matrix failed)\n' | tee -a "$OUT"
    exit 1
fi

printf '\n### checks\n' | tee -a "$OUT"
/usr/bin/python3 "$CHECK" "$MANIFEST" 2>&1 | tee -a "$OUT"
exit "${PIPESTATUS[0]}"
