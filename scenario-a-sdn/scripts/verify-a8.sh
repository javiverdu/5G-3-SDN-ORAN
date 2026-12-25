#!/usr/bin/env bash
# =============================================================================
# A8 — packet capture, OpenFlow measurement and cross-layer observability.
#
# Runs the reference 50 Mbit/s UDP flow with before/after flow and port
# snapshots and a bounded pcap on h1, then checks the cross-layer consistency
# of the experiment record. Writes results/a8-observability.txt.
#
# Must run as root:  sudo ./verify-a8.sh
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/a8-observability.txt"
MANIFEST="$ROOT/scenario-a-sdn/experiments/.a8-manifest.$$"
EXPERIMENT="$HERE/measurement/experiment.sh"
CHECK="$HERE/scripts/a8_check.py"
mkdir -p "$ROOT/results" "$ROOT/scenario-a-sdn/experiments"

if [[ $(id -u) -ne 0 ]]; then
    echo "[a8] must run as root: sudo $0" >&2
    exit 2
fi

if [[ $(docker inspect -f '{{.State.Running}}' scenario-a-osken 2>/dev/null) != "true" ]]; then
    echo "[a8] controller container scenario-a-osken is not running" >&2
    echo "[a8] run ./scenario-a-sdn/scripts/up-controller.sh first" >&2
    exit 2
fi

trap 'rm -f "$MANIFEST"' EXIT

printf '# A8 — packet capture, OpenFlow measurement and cross-layer observability\n# generated: %s\n# host: %s\n\n' \
    "$(date -Is)" "$(hostname)" > "$OUT"

"$EXPERIMENT" --proto udp --observe --duration 10 --manifest "$MANIFEST" 50 2>&1 | tee -a "$OUT"
rc=${PIPESTATUS[0]}
if [[ $rc -ne 0 ]]; then
    echo "[a8] observability experiment failed (rc=$rc)" | tee -a "$OUT"
    printf '\n### verdict\nA8 FAIL (experiment failed)\n' | tee -a "$OUT"
    exit 1
fi

printf '\n### checks\n' | tee -a "$OUT"
/usr/bin/python3 "$CHECK" "$MANIFEST" 2>&1 | tee -a "$OUT"
exit "${PIPESTATUS[0]}"
