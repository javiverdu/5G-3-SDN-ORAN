#!/usr/bin/env bash
# =============================================================================
# F2 — Host capability baseline.
#
# Read-only: records what the lab host offers before anything is installed or
# changed. Output goes to results/f2-host-baseline.txt and is committed as
# evidence. No sudo, no system modification.
#
# Usage: ./scripts/host-baseline.sh
# =============================================================================
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
OUT="$HERE/results/f2-host-baseline.txt"
mkdir -p "$HERE/results"

run() {  # run <label> <command...>
    local label=$1; shift
    printf '\n### %s\n$ %s\n' "$label" "$*"
    "$@" 2>&1 || echo "(exit $?)"
}

{
    echo "# F2 — host capability baseline"
    echo "# generated: $(date -Is)"
    echo "# host: $(hostname)"

    run "os"            bash -c 'cat /etc/os-release | sed -n "1,4p"'
    run "kernel"        uname -srm
    run "cpu"           bash -c 'nproc; grep -m1 "model name" /proc/cpuinfo'
    run "memory"        free -h
    run "disk"          df -h / /var/lib/docker /home

    run "docker"        docker version --format 'client={{.Client.Version}} server={{.Server.Version}}'
    run "compose"       docker compose version
    run "docker info"   bash -c 'docker info --format "driver={{.Driver}} root={{.DockerRootDir}} cgroup={{.CgroupVersion}} runtime={{.DefaultRuntime}}"'
    run "docker space"  docker system df

    run "ovs module"    bash -c 'modinfo -F filename openvswitch 2>/dev/null || echo "not available"'
    run "ovs loaded"    bash -c 'lsmod | grep -w openvswitch || echo "module not loaded"'

    run "mininet"       bash -c 'command -v mn && mn --version || echo "mn: MISSING"'
    run "ovs tools"     bash -c 'command -v ovs-vsctl && ovs-vsctl --version | head -2 || echo "ovs-vsctl: MISSING"'
    run "iperf3"        bash -c 'command -v iperf3 && iperf3 --version | head -1 || echo "iperf3: MISSING"'
    run "tcpdump"       bash -c 'command -v tcpdump && tcpdump --version | head -1 || echo "tcpdump: MISSING"'
    run "python"        bash -c 'command -v python3 && python3 -V'
    run "tc"            bash -c 'command -v tc && tc -V'

    run "docker images" docker images --format '{{.Repository}}:{{.Tag}} {{.Size}}'
    run "docker networks" docker network ls --format '{{.Name}} {{.Driver}}'
    run "docker containers" docker ps -a --format '{{.Names}} {{.Image}} {{.Status}}'

    run "ports in use"  bash -c 'ss -lntup 2>/dev/null | grep -E ":(6633|36421|36422|38412)\b" || echo "none of 6633/36421/36422/38412 is listening"'
    run "gh auth"       bash -c 'gh auth status 2>&1 | sed -n "1,4p"'
} >"$OUT"

echo "[f2] wrote $OUT"
sed -n '1,20p' "$OUT"
