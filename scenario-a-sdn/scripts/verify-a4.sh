#!/usr/bin/env bash
# =============================================================================
# A4 — verify the Dockerized OS-Ken controller (Scenario A gate 4).
#
# Checks: image and pinned version, container running with host networking,
# listener on TCP 6633, application loaded, no fatal error in the log.
#
# Runs without sudo (docker group). Writes results/a4-controller.txt.
# =============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$HERE/.." && pwd)
OUT="$ROOT/results/a4-controller.txt"
IMAGE="telecom-lab-osken:1.0"
NAME="scenario-a-osken"
mkdir -p "$ROOT/results"

exec > >(tee "$OUT") 2>&1

FAILS=0
ok()   { printf '[ok]   %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*"; FAILS=$((FAILS + 1)); }
hdr()  { printf '\n### %s\n' "$*"; }

port_listening() {
    local port="$1" hex out
    hex=$(printf '%04X' "$port")
    out=$(ss -ltn 2>/dev/null || true)
    grep -qE ":${port}\\b" <<<"$out" && return 0
    awk -v hex="$hex" 'FNR>1 && $4=="0A" { n=split($2,a,":"); if (toupper(a[n])==hex) found=1 } END { exit !found }' \
        /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

printf '# A4 — Dockerized OS-Ken controller\n# generated: %s\n# host: %s\n' \
    "$(date -Is)" "$(hostname)"

hdr "image"
if docker image inspect "$IMAGE" >/dev/null 2>&1; then
    ok "image present: $IMAGE"
    docker image inspect "$IMAGE" \
        --format 'id={{.Id}} created={{.Created}} labels={{json .Config.Labels}}'
else
    fail "image missing: $IMAGE (run ./up-controller.sh --build)"
fi
VERSION=$(docker run --rm "$IMAGE" pip show os-ken 2>/dev/null | awk '/^Version:/{print $2}')
[[ "$VERSION" == "3.1.1" ]] && ok "os-ken 3.1.1 installed in the image" || fail "os-ken version: ${VERSION:-unknown}"

hdr "container"
if [[ $(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null) == "true" ]]; then
    ok "container $NAME is running"
else
    fail "container $NAME is not running (run ./up-controller.sh)"
fi
NETMODE=$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$NAME" 2>/dev/null)
[[ "$NETMODE" == "host" ]] && ok "network mode: host" || fail "network mode: ${NETMODE:-unknown}"

hdr "listener"
if port_listening 6633; then
    ok "TCP 6633 is listening"
    LISTEN=$(ss -ltn 2>/dev/null || true)
    if grep -qE ':6633\b' <<<"$LISTEN"; then
        grep -E ':6633\b' <<<"$LISTEN" | sed 's/^/    /'
    else
        echo "    0.0.0.0:6633 LISTEN (verified via /proc/net/tcp; ss sock_diag unavailable)"
    fi
else
    fail "nothing listening on TCP 6633"
fi

hdr "application loaded"
LOG=$(docker logs "$NAME" 2>&1 || true)
if grep -qE 'loading app.*l2_learning' <<<"$LOG"; then
    ok "OS-Ken loaded l2_learning.py"
else
    fail "l2_learning.py does not appear in the controller log"
fi
if grep -qE 'BRICK|installing app|OskenApp' <<<"$LOG"; then
    ok "application instantiated (BRICK)"
else
    fail "no application instantiation line in the log"
fi
if grep -nE 'Traceback \(most recent call last\)|^CRITICAL|\[CRITICAL\]|^ERROR |\[ERROR\]' <<<"$LOG"; then
    fail "fatal error in the controller log"
    grep -nE 'Traceback \(most recent call last\)|^CRITICAL|\[CRITICAL\]|^ERROR |\[ERROR\]' <<<"$LOG" | head -10 | sed 's/^/    /'
else
    ok "no Traceback/CRITICAL/ERROR in the controller log"
fi
if grep -q 'RLock(s) were not greened' <<<"$LOG"; then
    ok "known eventlet warning present (non-fatal, documented)"
fi

hdr "app syntax inside the container"
if docker exec -i "$NAME" /usr/local/bin/python - <<'PY'
import ast
ast.parse(open('/app/l2_learning.py').read())
print('l2_learning.py parses')
PY
then
    ok "l2_learning.py parses inside the container"
else
    fail "l2_learning.py does not parse inside the container"
fi

hdr "log tail"
tail -20 <<<"$LOG" | sed 's/^/    /'

printf '\n### verdict\n'
if [[ $FAILS -eq 0 ]]; then
    echo "A4 PASS"
    exit 0
else
    echo "A4 FAIL ($FAILS check(s) failed)"
    exit 1
fi
