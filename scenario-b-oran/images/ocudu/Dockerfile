# telecom-lab-ocudu:1.0 — OCUDU gNB (ZMQ radio, E2 agent built in).
# Pinned source: ocudu/ocudu main @ 4baf4260014636f2b4adcca7eb0657cd890c0bd6
ARG REV=4baf4260014636f2b4adcca7eb0657cd890c0bd6

FROM ubuntu:26.04 AS build
ARG REV
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl build-essential cmake pkg-config \
        libfftw3-dev libmbedtls-dev libsctp-dev libyaml-cpp-dev libzmq3-dev \
    && rm -rf /var/lib/apt/lists/*
RUN mkdir -p /src \
    && curl -fsSL "https://github.com/ocudu/ocudu/archive/${REV}.tar.gz" \
       | tar -xz -C /src --strip-components=1
WORKDIR /src
RUN cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
        -DBUILD_TESTING=OFF -DENABLE_UHD=OFF -DENABLE_DPDK=OFF \
        -DENABLE_MKL=OFF -DENABLE_FFTZ=OFF -DENABLE_HWY=OFF -DENABLE_ARMPL=OFF \
        -DENABLE_SIDEKIQ=OFF -DENABLE_WERROR=OFF \
    && cmake --build build --target gnb -j"$(nproc)"

FROM ubuntu:26.04 AS runtime
ARG REV
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates libfftw3-single3 libsctp1 libyaml-cpp0.8 libmbedcrypto16 \
        libzmq5 libcap2-bin iproute2 iputils-ping tcpdump netcat-openbsd procps \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/build/apps/gnb/gnb /usr/local/bin/gnb
RUN ln -sf gnb /usr/local/bin/ocudu-gnb
LABEL org.opencontainers.image.title="telecom-lab-ocudu" \
      org.opencontainers.image.version="1.0" \
      org.opencontainers.image.revision="${REV}" \
      org.opencontainers.image.source="https://github.com/ocudu/ocudu"
WORKDIR /workspace
CMD ["sleep", "infinity"]
