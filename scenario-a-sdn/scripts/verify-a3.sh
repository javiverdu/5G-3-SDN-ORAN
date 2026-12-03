#!/usr/bin/env bash
# =============================================================================
# A3 — Reference topology and traffic shaping (Scenario A gate 3).
#
# Builds s1-s2-s3 + h1-h4 with the frozen IPs/DPIDs, applies TBF TCLink
# shaping to every link, checks the qdiscs and proves forwarding.
#
# Must run as root:  sudo ./verify-a3.sh
# Writes results/a3-topology.txt and exits non-zero if any check fails.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/a3-topology.txt"
CHECK="$HERE/scripts/a3_check.py"
mkdir -p "$ROOT/results"

if [[ $(id -u) -ne 0 ]]; then
    echo "[a3] must run as root: sudo $0" >&2
    exit 2
fi

printf '# A3 — reference topology and traffic shaping\n# generated: %s\n# host: %s\n\n' \
    "$(date -Is)" "$(hostname)" > "$OUT"

/usr/bin/python3 "$CHECK" 2>&1 | tee -a "$OUT"
rc=${PIPESTATUS[0]}

if [[ $rc -eq 127 || $rc -eq 126 ]]; then
    echo "[a3] could not execute $CHECK" | tee -a "$OUT"
fi
exit "$rc"
