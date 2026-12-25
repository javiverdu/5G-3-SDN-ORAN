#!/usr/bin/env bash
# =============================================================================
# B2 — stop the Scenario B RAN containers (the core profile stays up).
# =============================================================================
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
docker compose -f "$HERE/compose/docker-compose.oran.yaml" down
