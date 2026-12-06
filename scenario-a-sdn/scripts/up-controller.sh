#!/usr/bin/env bash
# =============================================================================
# A4 — build and start the Scenario A OS-Ken controller.
#
# Idempotent: builds telecom-lab-osken:1.0 if missing (or with --build), then
# (re)creates the container scenario-a-osken with host networking so the OVS
# switches can reach OpenFlow 1.3 on TCP 6633.
#
# The controller must be running before the Mininet switches start.
#
# Usage: ./up-controller.sh [--build]
# =============================================================================
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
IMAGE="telecom-lab-osken:1.0"
NAME="scenario-a-osken"
BUILD=0
[[ "${1:-}" == "--build" ]] && BUILD=1

if ! docker image inspect "$IMAGE" >/dev/null 2>&1 || [[ $BUILD -eq 1 ]]; then
    echo "[a4] building $IMAGE from $HERE/controller"
    docker build -t "$IMAGE" "$HERE/controller"
fi

if docker ps -a --format '{{.Names}}' | grep -qx "$NAME"; then
    echo "[a4] removing previous container $NAME"
    docker rm -f "$NAME" >/dev/null
fi

echo "[a4] starting $NAME (host network, OpenFlow 1.3 on 6633)"
docker run -d --name "$NAME" --network host --restart no "$IMAGE" >/dev/null

echo "[a4] waiting for the controller to listen on 6633"
for _ in $(seq 1 30); do
    LISTEN=$(ss -ltn 2>/dev/null || true)
    if grep -qE ':(6633)\b' <<<"$LISTEN"; then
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
