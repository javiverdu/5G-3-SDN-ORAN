#!/bin/bash
# Project 3 core profile — UPF init (derived from Project 2 docker_open5gs upf_init.sh).

export LC_ALL=C.UTF-8
export LANG=C.UTF-8
export IP_ADDR=$(awk 'END{print $1}' /etc/hosts)
export IF_NAME=$(ip r | awk '/default/ { print $5 }')

# use nftables instead of iptables
update-alternatives --set iptables "$(which iptables-nft)" >/dev/null
update-alternatives --set ip6tables "$(which ip6tables-nft)" >/dev/null

# Remove UPF Interfaces if they exist
ip link delete $UPF_INTERNET_APN_IF_NAME 2>/dev/null
ip link delete $UPF_IMS_APN_IF_NAME 2>/dev/null

# Validate interface names based on UPF_TUNTAP_MODE
if [ "$UPF_TUNTAP_MODE" = "tap" ]; then
    if [[ "$UPF_INTERNET_APN_IF_NAME" != *"tap"* ]] || [[ "$UPF_IMS_APN_IF_NAME" != *"tap"* ]]; then
        echo "Error: When UPF_TUNTAP_MODE is 'tap', both UPF_INTERNET_APN_IF_NAME and UPF_IMS_APN_IF_NAME must contain 'tap'"
        exit 1
    fi
elif [ "$UPF_TUNTAP_MODE" = "tun" ]; then
    if [[ "$UPF_INTERNET_APN_IF_NAME" == *"tap"* ]] || [[ "$UPF_IMS_APN_IF_NAME" == *"tap"* ]]; then
        echo "Error: When UPF_TUNTAP_MODE is 'tun', UPF_INTERNET_APN_IF_NAME and UPF_IMS_APN_IF_NAME must not contain 'tap'"
        exit 1
    fi
else
    echo "Error: UPF_TUNTAP_MODE must be either 'tap' or 'tun'"
    exit 1
fi

# No NAT on N6 (the data network must see the real UE address).
python3 /mnt/upf/tun_if.py --tun_ifname $UPF_INTERNET_APN_IF_NAME --tun_ifmode $UPF_TUNTAP_MODE --ipv4_range $UE_IPV4_INTERNET --ipv6_range 2001:230:cafe::/48 --no_nat_ipv4_addr $PCSCF_IP --no_nat_ipv6_addr 2001:230:eafe::1 --nat_rule no
python3 /mnt/upf/tun_if.py --tun_ifname $UPF_IMS_APN_IF_NAME --tun_ifmode $UPF_TUNTAP_MODE --ipv4_range $UE_IPV4_IMS --ipv6_range 2001:230:babe::/48 --no_nat_ipv4_addr $PCSCF_IP --no_nat_ipv6_addr 2001:230:eafe::1 --nat_rule no

UE_IPV4_INTERNET_APN_GATEWAY_IP=$(python3 /mnt/upf/ip_utils.py --ip_range $UE_IPV4_INTERNET)
UE_IPV4_IMS_TUN_IP=$(python3 /mnt/upf/ip_utils.py --ip_range $UE_IPV4_IMS)

cp /mnt/upf/upf.yaml install/etc/open5gs
for var in UPF_N4_IP UPF_N3_IP SMF_N4_IP \
           UE_IPV4_INTERNET_APN_GATEWAY_IP UE_IPV4_INTERNET_APN_SUBNET \
           UE_IPV4_IMS_TUN_IP UE_IPV4_IMS_SUBNET MAX_NUM_UE \
           UPF_INTERNET_APN_IF_NAME UPF_IMS_APN_IF_NAME; do
    sed -i "s|${var}|${!var}|g" install/etc/open5gs/upf.yaml
done

cd install/bin
exec ./open5gs-upfd $@

# Sync docker time
#ln -snf /usr/share/zoneinfo/$TZ /etc/localtime && echo $TZ > /etc/timezone
