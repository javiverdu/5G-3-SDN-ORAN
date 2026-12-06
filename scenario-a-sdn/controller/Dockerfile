# Scenario A controller: OS-Ken 3.1.1 (OpenFlow 1.3) with the learning switch.
#
# Pinned by the brief: OS-Ken 3.1.1, image telecom-lab-osken:1.0, container
# scenario-a-osken, host networking, TCP 6633.

FROM python:3.11-slim

LABEL org.opencontainers.image.title="telecom-lab-osken" \
      org.opencontainers.image.version="1.0" \
      org.opencontainers.image.description="OS-Ken 3.1.1 SDN controller for Project 3 Scenario A" \
      org.opencontainers.image.source="https://github.com/javiverdu/5G-3-SDN-ORAN"

# os-ken is the OpenStack fork of Ryu. Pin the exact version: the brief fixes
# 3.1.1 and the lab evidence must be reproducible.
RUN pip install --no-cache-dir os-ken==3.1.1

WORKDIR /app
COPY l2_learning.py /app/l2_learning.py

EXPOSE 6633

# --ofp-listen-host 0.0.0.0 + host networking => switches reach 127.0.0.1:6633.
# --verbose keeps the packet-in / MAC-learning / flow-mod trail in the log.
CMD ["osken-manager", \
     "--ofp-listen-host", "0.0.0.0", \
     "--ofp-tcp-listen-port", "6633", \
     "--verbose", \
     "/app/l2_learning.py"]
