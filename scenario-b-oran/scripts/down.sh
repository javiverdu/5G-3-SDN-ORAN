#!/usr/bin/env bash
# =============================================================================
# B2 — stop the Scenario B RAN containers (the core profile stays up).
# Includes the xApps profile services started by the B7-B10 gates so that the
# ran-net network can be removed cleanly.
# =============================================================================
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
docker compose -f "$HERE/compose/docker-compose.oran.yaml" --profile xapps down
