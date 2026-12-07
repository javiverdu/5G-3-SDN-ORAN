#!/usr/bin/env bash
# =============================================================================
# A6 — Learning-switch behaviour (Scenario A gate 6).
#
# Requires the OS-Ken container from A4. Proves table-miss, MAC learning,
# flood-then-install, the h1-s1-s2-s3-h4 port map, switch-local forwarding and
# full reachability.
#
# Must run as root:  sudo ./verify-a6.sh
# Writes results/a6-learning.txt and exits non-zero if any check fails.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/a6-learning.txt"
CHECK="$HERE/scripts/a6_check.py"
mkdir -p "$ROOT/results"

if [[ $(id -u) -ne 0 ]]; then
    echo "[a6] must run as root: sudo $0" >&2
    exit 2
fi

printf '# A6 — learning-switch behaviour\n# generated: %s\n# host: %s\n\n' \
    "$(date -Is)" "$(hostname)" > "$OUT"

/usr/bin/python3 "$CHECK" 2>&1 | tee -a "$OUT"
exit "${PIPESTATUS[0]}"
