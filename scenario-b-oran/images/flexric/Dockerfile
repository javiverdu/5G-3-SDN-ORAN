# telecom-lab-flexric:1.0 — FlexRIC Near-RT RIC (E2AP v3.01, KPM v3.00, RC v1.03).
# Pinned source: openaicellular/flexric @ 1f04cc558ebc8da9de6a620762bc02f5db4ecb4a
ARG REV=1f04cc558ebc8da9de6a620762bc02f5db4ecb4a

FROM ubuntu:24.04 AS build
ARG REV
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl build-essential clang cmake pkg-config swig \
        libblocksruntime-dev libsctp-dev libpcre2-dev python3 python3-dev \
    && rm -rf /var/lib/apt/lists/*
RUN mkdir -p /src \
    && curl -fsSL "https://github.com/openaicellular/flexric/archive/${REV}.tar.gz" \
       | tar -xz -C /src --strip-components=1
WORKDIR /src
# FlexRIC's eq.h uses _Static_assert with _Generic for GCC, which GCC 13
# rejects as non-constant; the repo ships a clang path for this exact case.
RUN cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
        -DE2AP_VERSION=E2AP_V3 -DKPM_VERSION=KPM_V3_00 \
        -DNEAR_RIC_INSTALL=ON -DEMU_AGENT_INSTALL=ON \
    && cmake --build build -j"$(nproc)" \
    && cmake --install build

FROM ubuntu:24.04 AS runtime
ARG REV
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates libblocksruntime0 libsctp1 libpcre2-8-0 python3 \
        iproute2 iputils-ping tcpdump netcat-openbsd procps \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /usr/local/lib/flexric /usr/local/lib/flexric
COPY --from=build /usr/local/etc/flexric /usr/local/etc/flexric
COPY --from=build /usr/local/bin /usr/local/bin
# XAPP_C_INSTALL references targets that this commit does not build, so the
# monitor xApps are copied directly from the build tree.
COPY --from=build /src/build/examples/xApp/c/monitor/xapp_kpm_moni /usr/local/bin/
COPY --from=build /src/build/examples/xApp/c/monitor/xapp_gtp_mac_rlc_pdcp_moni /usr/local/bin/
ENV LD_LIBRARY_PATH=/usr/local/lib/flexric
LABEL org.opencontainers.image.title="telecom-lab-flexric" \
      org.opencontainers.image.version="1.0" \
      org.opencontainers.image.revision="${REV}" \
      org.opencontainers.image.source="https://github.com/openaicellular/flexric"
WORKDIR /workspace
CMD ["sleep", "infinity"]
