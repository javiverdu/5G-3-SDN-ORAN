#!/usr/bin/env bash
# =============================================================================
# A4 — build and start the Scenario A OS-Ken controller.
#
# Idempotent: builds telecom-lab-osken:1.0 if missing (or with --build), then
# (re)creates the container scenario-a-osken with host networking so the OVS
# switches can reach OpenFlow 1.3 on TCP 6633.
#
# The controller directory is bind-mounted read-only at /app so an alternative
# OS-Ken app (e.g. classify_policy.py for Phase 10) can be started without
# rebuilding the pinned image.
#
# The controller must be running before the Mininet switches start.
#
# Usage: ./up-controller.sh [--build] [--app FILE]
# =============================================================================
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
IMAGE="telecom-lab-osken:1.0"
NAME="scenario-a-osken"
BUILD=0
APP="l2_learning.py"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --build) BUILD=1; shift ;;
        --app)   APP="${2:?--app needs a file name}"; shift 2 ;;
        -h|--help)
            sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) echo "[a4] unknown option: $1" >&2; exit 2 ;;
    esac
done

if ! docker image inspect "$IMAGE" >/dev/null 2>&1 || [[ $BUILD -eq 1 ]]; then
    echo "[a4] building $IMAGE from $HERE/controller"
    docker build -t "$IMAGE" "$HERE/controller"
fi

if [[ ! -f "$HERE/controller/$APP" ]]; then
    echo "[a4] controller app not found: $HERE/controller/$APP" >&2
    exit 2
fi

if docker ps -a --format '{{.Names}}' | grep -qx "$NAME"; then
    echo "[a4] removing previous container $NAME"
    docker rm -f "$NAME" >/dev/null
fi

echo "[a4] starting $NAME (host network, OpenFlow 1.3 on 6633, app $APP)"
if [[ "$APP" == "l2_learning.py" ]]; then
    docker run -d --name "$NAME" --network host --restart no \
        -v "$HERE/controller:/app:ro" "$IMAGE" >/dev/null
else
    docker run -d --name "$NAME" --network host --restart no \
        -v "$HERE/controller:/app:ro" "$IMAGE" \
        osken-manager --ofp-listen-host 0.0.0.0 \
        --ofp-tcp-listen-port 6633 --verbose "/app/$APP" >/dev/null
fi

port_listening() {
    local port="$1" hex out
    hex=$(printf '%04X' "$port")
    out=$(ss -ltn 2>/dev/null || true)
    grep -qE ":${port}\\b" <<<"$out" && return 0
    # Fallback when the running kernel does not provide sock_diag for ss:
    # /proc/net/tcp{,6} lists LISTEN sockets (state 0A) with the port in hex.
    awk -v hex="$hex" 'FNR>1 && $4=="0A" { n=split($2,a,":"); if (toupper(a[n])==hex) found=1 } END { exit !found }' \
        /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

echo "[a4] waiting for the controller to listen on 6633"
for _ in $(seq 1 30); do
    if port_listening 6633; then
        echo "[a4] listening on 6633"
        exit 0
    fi
    if [[ $(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null) != "true" ]]; then
        echo "[a4] container exited during startup" >&2
        docker logs "$NAME" >&2
        exit 1
    fi
    sleep 1
done

echo "[a4] controller did not listen on 6633 within 30 s" >&2
docker logs "$NAME" >&2
exit 1
