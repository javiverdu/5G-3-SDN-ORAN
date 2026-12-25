#!/bin/bash
# Project 3 core profile — SMF init (derived from Project 2 docker_open5gs smf_init.sh).

export LC_ALL=C.UTF-8
export LANG=C.UTF-8
export IP_ADDR=$(awk 'END{print $1}' /etc/hosts)
export IF_NAME=$(ip r | awk '/default/ { print $5 }')

[ ${#MNC} == 3 ] && EPC_DOMAIN="epc.mnc${MNC}.mcc${MCC}.3gppnetwork.org" || EPC_DOMAIN="epc.mnc0${MNC}.mcc${MCC}.3gppnetwork.org"

UE_IPV4_INTERNET_APN_GATEWAY_IP=$(python3 /mnt/smf/ip_utils.py --ip_range $UE_IPV4_INTERNET)
UE_IPV4_IMS_TUN_IP=$(python3 /mnt/smf/ip_utils.py --ip_range $UE_IPV4_IMS)

cp /mnt/smf/smf.yaml install/etc/open5gs
cp /mnt/smf/smf.conf install/etc/freeDiameter
cp /mnt/smf/make_certs.sh install/etc/freeDiameter

for var in SMF_SBI_IP SMF_N4_IP SCP_IP NRF_IP UPF_N4_IP SMF_DNS1 SMF_DNS2 \
           UE_IPV4_INTERNET_APN_GATEWAY_IP UE_IPV4_INTERNET_APN_SUBNET \
           UE_IPV4_IMS_TUN_IP UE_IPV4_IMS_SUBNET PCSCF_IP MAX_NUM_UE; do
    sed -i "s|${var}|${!var}|g" install/etc/open5gs/smf.yaml
done

for var in SMF_N4_IP PCRF_IP EPC_DOMAIN PCRF_BIND_PORT LD_LIBRARY_PATH \
           OCS_BIND_PORT OCS_IP OSMOEPDG_IP; do
    sed -i "s|${var}|${!var}|g" install/etc/freeDiameter/smf.conf
done
sed -i "s|SMF_IP|${SMF_N4_IP}|g" install/etc/freeDiameter/smf.conf
sed -i "s|EPC_DOMAIN|${EPC_DOMAIN}|g" install/etc/freeDiameter/make_certs.sh

# Generate TLS certificates for the Diameter stack (harmless for 5G SA).
./install/etc/freeDiameter/make_certs.sh install/etc/freeDiameter >/dev/null 2>&1

cd install/bin
exec ./open5gs-smfd $@

# Sync docker time
#ln -snf /usr/share/zoneinfo/$TZ /etc/localtime && echo $TZ > /etc/timezone
