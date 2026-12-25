#!/bin/bash
# Project 3 core profile — AMF init (derived from Project 2 docker_open5gs amf_init.sh).

cp /mnt/amf/amf.yaml install/etc/open5gs
for var in AMF_SBI_IP AMF_N2_IP SCP_IP NRF_IP MNC MCC TAC NETWORK_NAME MAX_NUM_UE; do
    sed -i "s|${var}|${!var}|g" install/etc/open5gs/amf.yaml
done

cd install/bin
exec ./open5gs-amfd $@

# Sync docker time
#ln -snf /usr/share/zoneinfo/$TZ /etc/localtime && echo $TZ > /etc/timezone
