#!/usr/bin/env bash
# =============================================================================
# A7 — controlled traffic matrix for Scenario A.
#
# Runs one controlled iperf3 experiment per (protocol, offered rate) pair:
# TCP and UDP h1 -> h4 at 50 / 80 / 100 Mbit/s by default. Each run gets its
# own directory under scenario-a-sdn/experiments/<run_id>/ with the raw iperf3
# JSON, server log, ping log, result.json and summary.txt.
#
# Requires the OS-Ken controller container (up-controller.sh) and root
# (Mininet):  sudo ./experiment.sh [--proto both|tcp|udp] [--duration 10]
#                                  [--observe] [--pcap-limit 25000]
#                                  [--manifest FILE] [RATE ...]
# --observe adds the A8 before/after flow+port snapshots and bounded pcap.
# =============================================================================
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
EXP_ROOT="$ROOT/scenario-a-sdn/experiments"

PROTO="both"
DURATION=10
MANIFEST=""
OBSERVE=0
PCAP_LIMIT=25000
EXTRA=()
RATES=()

usage() {
    sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --proto)      PROTO="${2:?--proto needs a value}"; shift 2 ;;
        --duration)   DURATION="${2:?--duration needs a value}"; shift 2 ;;
        --manifest)   MANIFEST="${2:?--manifest needs a file}"; shift 2 ;;
        --observe)    OBSERVE=1; shift ;;
        --pcap-limit) PCAP_LIMIT="${2:?--pcap-limit needs a value}"; shift 2 ;;
        -h|--help)    usage; exit 0 ;;
        -*)           echo "[exp] unknown option: $1" >&2; usage >&2; exit 2 ;;
        *)            RATES+=("$1"); shift ;;
    esac
done

if [[ $OBSERVE -eq 1 ]]; then
    EXTRA+=(--observe --pcap-limit "$PCAP_LIMIT")
fi

case "$PROTO" in
    both) PROTOS=(tcp udp) ;;
    tcp)  PROTOS=(tcp) ;;
    udp)  PROTOS=(udp) ;;
    *)    echo "[exp] invalid --proto: $PROTO" >&2; exit 2 ;;
esac

if [[ ${#RATES[@]} -eq 0 ]]; then
    RATES=(50 80 100)
fi

if [[ $(id -u) -ne 0 ]]; then
    echo "[exp] must run as root: sudo $0" >&2
    exit 2
fi

if [[ $(docker inspect -f '{{.State.Running}}' scenario-a-osken 2>/dev/null) != "true" ]]; then
    echo "[exp] controller container scenario-a-osken is not running" >&2
    echo "[exp] start it first: $ROOT/scenario-a-sdn/scripts/up-controller.sh" >&2
    exit 2
fi

mkdir -p "$EXP_ROOT"
if [[ -n "$MANIFEST" ]]; then
    : > "$MANIFEST"
fi

for proto in "${PROTOS[@]}"; do
    for rate in "${RATES[@]}"; do
        run_id="$(date +%Y%m%dT%H%M%S)_${proto}_${rate}mbit"
        out="$EXP_ROOT/$run_id"
        echo "[exp] run $proto ${rate} Mbit/s -> $out"
        /usr/bin/python3 "$HERE/run_experiment.py" \
            --proto "$proto" --rate "$rate" \
            --duration "$DURATION" --out "$out" "${EXTRA[@]}"
        if [[ -n "$MANIFEST" ]]; then
            printf '%s\n' "$out" >> "$MANIFEST"
        fi
    done
done

echo "[exp] matrix complete: ${#PROTOS[@]} protocol(s) x ${#RATES[@]} rate(s)"
