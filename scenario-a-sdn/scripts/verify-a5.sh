#!/usr/bin/env bash
# =============================================================================
# A5 — OpenFlow 1.3 integration and switch-controller connectivity.
#
# Requires the OS-Ken container from A4 to be running (up-controller.sh).
# Must run as root:  sudo ./verify-a5.sh
# Writes results/a5-openflow.txt and exits non-zero if any check fails.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/a5-openflow.txt"
CHECK="$HERE/scripts/a5_check.py"
mkdir -p "$ROOT/results"

if [[ $(id -u) -ne 0 ]]; then
    echo "[a5] must run as root: sudo $0" >&2
    exit 2
fi

printf '# A5 — OpenFlow 1.3 integration and fail-secure mode\n# generated: %s\n# host: %s\n\n' \
    "$(date -Is)" "$(hostname)" > "$OUT"

/usr/bin/python3 "$CHECK" 2>&1 | tee -a "$OUT"
exit "${PIPESTATUS[0]}"
