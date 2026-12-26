#!/usr/bin/env bash
# =============================================================================
# build-xapps.sh — compile the Project 3 xApps against the pinned FlexRIC.
#
# FlexRIC is fetched at the pinned commit into a temporary directory under
# /tmp (tmpfs on the lab host), built in a throwaway Ubuntu 24.04 container
# with clang (the same compiler path as telecom-lab-flexric:1.0), and the
# resulting binaries are copied to scenario-b-oran/xapps/build/. The build
# tree lives outside the repository and the container layer is discarded on
# exit, so no large artifacts are left on disk.
#
# Usage: ./scenario-b-oran/xapps/build-xapps.sh
# =============================================================================
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
REV=${FLEXRIC_REV:-1f04cc558ebc8da9de6a620762bc02f5db4ecb4a}
OUT="$HERE/build"
mkdir -p "$OUT"

WORK=$(mktemp -d /tmp/p3-xapps-build.XXXXXX)
cleanup() {
    if [[ -d "$WORK" ]]; then
        docker run --rm -v "$WORK:/w" ubuntu:24.04 sh -c 'rm -rf /w/* /w/.[!.]*' >/dev/null 2>&1 || true
        rmdir "$WORK" 2>/dev/null || true
    fi
}
trap cleanup EXIT
mkdir -p "$WORK/src" "$WORK/build"

echo "[fetch] openaicellular/flexric @ $REV"
curl -fsSL "https://github.com/openaicellular/flexric/archive/${REV}.tar.gz" \
  | tar -xz -C "$WORK/src" --strip-components=1

cp "$HERE/kpm/xapp_kpm_p3.c" "$WORK/src/examples/xApp/c/monitor/"
cat >> "$WORK/src/examples/xApp/c/monitor/CMakeLists.txt" <<'EOF'

add_executable(xapp_kpm_p3
        xapp_kpm_p3.c
        ../../../../src/util/alg_ds/alg/defer.c
        )

target_link_libraries(xapp_kpm_p3
        PUBLIC
        e42_xapp
        -pthread
        -lsctp
        -ldl
        )
EOF

echo "[build] compiling xapp_kpm_p3 with clang"
docker run --rm --name p3-xapp-build \
  -v "$WORK/src:/src" \
  -v "$WORK/build:/build" \
  -v "$OUT:/out" \
  ubuntu:24.04 bash -c '
    set -euo pipefail
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y --no-install-recommends --no-install-suggests \
      ca-certificates build-essential clang cmake pkg-config swig \
      libblocksruntime-dev libsctp-dev libpcre2-dev python3 python3-dev >/dev/null
    cmake -S /src -B /build -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
      -DE2AP_VERSION=E2AP_V3 -DKPM_VERSION=KPM_V3_00 \
      -DNEAR_RIC_INSTALL=ON -DEMU_AGENT_INSTALL=ON -DUNIT_TEST=FALSE >/dev/null
    cmake --build /build --target xapp_kpm_p3 -j"$(nproc)"
    cp /build/examples/xApp/c/monitor/xapp_kpm_p3 /out/xapp_kpm_p3.new
    mv -f /out/xapp_kpm_p3.new /out/xapp_kpm_p3
  '

ls -l "$OUT/xapp_kpm_p3"
echo "[ok] xApps built under $OUT"
