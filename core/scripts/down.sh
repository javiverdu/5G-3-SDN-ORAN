#!/usr/bin/env bash
# =============================================================================
# B1 — stop the Project 3 core profile (keeps the MongoDB volume by default).
#
# Usage: ./scripts/down.sh [-v]    (-v also removes the subscriber volume)
# =============================================================================
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
COMPOSE=(docker compose --env-file "$HERE/config/core.env" -f "$HERE/docker-compose.yaml")

if [[ "${1:-}" == "-v" ]]; then
    "${COMPOSE[@]}" down -v
else
    "${COMPOSE[@]}" down
fi
