# telecom-lab-srsue:1.0 — srsUE (srsRAN_4G) with ZeroMQ RF frontend.
# Pinned source: srsran/srsRAN_4G release_26_10 = a5ed6e78f10974a8dce820e8d60a6edf1f062c70
ARG REV=a5ed6e78f10974a8dce820e8d60a6edf1f062c70

FROM ubuntu:24.04 AS build
ARG REV
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl build-essential cmake pkg-config \
        libfftw3-dev libmbedtls-dev libboost-program-options-dev \
        libconfig++-dev libsctp-dev libzmq3-dev \
    && rm -rf /var/lib/apt/lists/*
RUN mkdir -p /src \
    && curl -fsSL "https://github.com/srsran/srsRAN_4G/archive/${REV}.tar.gz" \
       | tar -xz -C /src --strip-components=1
WORKDIR /src
RUN cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
        -DENABLE_SRSUE=ON -DENABLE_SRSENB=OFF -DENABLE_SRSEPC=OFF \
        -DENABLE_GUI=OFF -DENABLE_UHD=OFF -DENABLE_BLADERF=OFF \
        -DENABLE_SOAPYSDR=OFF -DENABLE_SKIQ=OFF -DENABLE_ZEROMQ=ON \
        -DENABLE_HARDSIM=OFF -DENABLE_WERROR=OFF \
    && cmake --build build --target srsue -j"$(nproc)" \
    && cmake --install build

FROM ubuntu:24.04 AS runtime
ARG REV
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates libfftw3-single3 libmbedtls14t64 libmbedcrypto7t64 \
        libmbedx509-1t64 libboost-program-options1.83.0 libconfig++9v5 \
        libsctp1 libzmq5 iproute2 iputils-ping tcpdump netcat-openbsd procps iperf3 \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /usr/local/bin /usr/local/bin
COPY --from=build /usr/local/lib /usr/local/lib
RUN ldconfig
LABEL org.opencontainers.image.title="telecom-lab-srsue" \
      org.opencontainers.image.version="1.0" \
      org.opencontainers.image.revision="${REV}" \
      org.opencontainers.image.source="https://github.com/srsran/srsRAN_4G"
WORKDIR /workspace
CMD ["sleep", "infinity"]
