#!/usr/bin/env bash
# =============================================================================
# B1 — bring up the Project 3 Open5GS core profile on split networks.
#
# Refuses to start while the Project 2 stack is running or its networks exist:
# both stacks claim the same subnets (notably 10.20.6.0/24) and must be
# mutually exclusive on this host (AGENTS D2 / R8).
#
# Idempotent: starts the compose profile, waits for MongoDB/WebUI/core
# functions, and provisions the reference subscriber (001011234567895, APN
# internet, same public lab values as Project 2).
#
# Usage: ./scripts/up.sh
# =============================================================================
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
COMPOSE=(docker compose --env-file "$HERE/config/core.env" -f "$HERE/docker-compose.yaml")
set -a; . "$HERE/config/core.env"; set +a

if [[ $(id -u) -eq 0 ]]; then
    echo "[b1] run as your user (docker group), not with sudo: compose mounts and files stay user-owned" >&2
    exit 2
fi

echo "[b1] checking the Project 2 stack is not running"
p2_running=$(docker ps --format '{{.Names}}' | grep -E '^(scenario-b-|sb-iperf3$|juice-shop$|nr_gnb$|nr_ue$|amf$|smf$|upf$|nrf$|scp$|ausf$|udr$|udm$|pcf$|bsf$|nssf$|mongo$|webui$)' || true)
if [[ -n "$p2_running" ]]; then
    echo "[b1] Project 2 containers are still running:" >&2
    printf '  %s\n' $p2_running >&2
    echo "[b1] stop them first (Project 2 compose down / labs cleanup), then re-run" >&2
    exit 2
fi
for net in dn-net docker_open5gs_default app-net security-net; do
    if docker network inspect "$net" >/dev/null 2>&1; then
        echo "[b1] Project 2 network '$net' still exists; run 'docker network rm $net' after stopping Project 2" >&2
        exit 2
    fi
done

# Open5GS UDM home-network test keys are ignored by Git (*.key); restore them
# from the Project 2 upstream copy if this checkout does not have them.
for key in curve25519-1.key secp256r1-2.key; do
    if [[ ! -f "$HERE/config/udm/$key" ]]; then
        src="$ROOT/../5G-2-Security/scenario-b/upstream/udm/$key"
        if [[ -f "$src" ]]; then
            cp "$src" "$HERE/config/udm/$key"
            echo "[b1] restored ignored UDM test key $key from the Project 2 upstream copy"
        else
            echo "[b1] missing $HERE/config/udm/$key (Open5GS test key, ignored by Git); copy it from the upstream Open5GS UDM config" >&2
            exit 1
        fi
    fi
done

echo "[b1] starting project3-ric-lab core containers"
"${COMPOSE[@]}" up -d --no-build \
    mongo webui nrf scp ausf udr udm pcf bsf nssf smf upf amf dn

echo "[b1] waiting for MongoDB"
ready=0
for _ in $(seq 1 30); do
    if docker exec p3-mongo mongosh --quiet --eval 'db.adminCommand({ping:1}).ok' 2>/dev/null | grep -qx 1; then
        ready=1; break
    fi
    sleep 1
done
[[ $ready -eq 1 ]] || { echo "[b1] MongoDB did not become ready" >&2; exit 1; }

echo "[b1] waiting for WebUI container"
ready=0
for _ in $(seq 1 30); do
    if docker exec p3-webui true 2>/dev/null; then ready=1; break; fi
    sleep 1
done
[[ $ready -eq 1 ]] || { echo "[b1] WebUI container did not start" >&2; exit 1; }

echo "[b1] waiting for AMF/SMF/UPF to start"
for container in p3-nrf p3-amf p3-smf p3-upf; do
    ready=0
    for _ in $(seq 1 45); do
        if docker exec "$container" sh -c 'true' 2>/dev/null; then
            log=$(docker logs "$container" 2>&1 || true)
            if grep -qiE 'open5gs-(nrf|amfd|smfd|upfd)|Deploying component' <<<"$log"; then
                ready=1; break
            fi
        fi
        sleep 1
    done
    [[ $ready -eq 1 ]] && echo "[b1]   $container started" || { echo "[b1] $container did not start" >&2; exit 1; }
done
# Let SBI registrations and the SMF-UPF PFCP association settle.
sleep 5

echo "[b1] provisioning subscriber $UE1_IMSI (idempotent)"
existing=$(docker exec p3-webui misc/db/open5gs-dbctl showall 2>&1 || true)
if grep -q "$UE1_IMSI" <<<"$existing"; then
    echo "[b1] subscriber $UE1_IMSI already present"
else
    added=0
    for _ in $(seq 1 20); do
        if docker exec p3-webui misc/db/open5gs-dbctl \
                add_ue_with_apn "$UE1_IMSI" "$UE1_KI" "$UE1_OPC" "$UE1_APN" >/dev/null 2>&1; then
            added=1; break
        fi
        sleep 1
    done
    [[ $added -eq 1 ]] || { echo "[b1] subscriber provisioning failed" >&2; exit 1; }
    echo "[b1] subscriber $UE1_IMSI provisioned (APN $UE1_APN)"
fi

echo
echo "[b1] container status:"
"${COMPOSE[@]}" ps
