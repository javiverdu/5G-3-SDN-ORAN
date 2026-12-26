#!/usr/bin/env bash
# =============================================================================
# B2 — start the Scenario B RAN containers on project3-ric-lab_ran-net.
#
# Requires the Project 3 core profile (B1) to be up: n2-net and n3-net are
# external networks owned by core/docker-compose.yaml.
#
# Idempotent. B2 runs the three containers idle (sleep infinity); B3–B5 switch
# each service to its real application command.
# =============================================================================
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
COMPOSE=(docker compose -f "$HERE/compose/docker-compose.oran.yaml")

if [[ $(id -u) -eq 0 ]]; then
    echo "[b2] run as your user (docker group), not with sudo" >&2
    exit 2
fi

for net in project3-ric-lab_n2-net project3-ric-lab_n3-net; do
    if ! docker network inspect "$net" >/dev/null 2>&1; then
        echo "[b2] missing core network $net; start the core first: ./core/scripts/up.sh" >&2
        exit 2
    fi
done

for image in telecom-lab-flexric:1.0 telecom-lab-ocudu:1.0 telecom-lab-srsue:1.0; do
    if ! docker image inspect "$image" >/dev/null 2>&1; then
        echo "[b2] missing image $image; build it from scenario-b-oran/images/ first" >&2
        exit 2
    fi
done

if [[ ! -x "$HERE/xapps/build/xapp_kpm_p3" ]]; then
    echo "[b2] missing xApp binary $HERE/xapps/build/xapp_kpm_p3; run $HERE/xapps/build-xapps.sh first" >&2
    exit 2
fi

echo "[b2] starting RAN containers (ran-net 10.20.11.0/24)"
"${COMPOSE[@]}" up -d --no-build

echo "[b2] waiting for containers"
for c in p3-flexric p3-gnb p3-srsue; do
    for _ in $(seq 1 20); do
        if [[ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)" == "true" ]]; then
            echo "[b2]   $c running"
            break
        fi
        sleep 1
    done
    [[ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)" == "true" ]] || {
        echo "[b2] $c did not start" >&2; exit 1; }
done
