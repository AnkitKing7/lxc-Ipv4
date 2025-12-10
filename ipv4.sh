#!/bin/bash

echo "[+] Detecting Host NIC..."
NIC=$(ip route | grep default | awk '{print $5}')
echo "Detected NIC: $NIC"

echo "[+] Detecting Host Public IPv4..."
PUBIP=$(curl -s https://ipinfo.io/ip)
echo "Public IP: $PUBIP"

echo "[+] Detecting Gateway..."
GATEWAY=$(ip route | grep default | awk '{print $3}')
echo "Gateway: $GATEWAY"

echo "[+] Installing bridge-utils..."
apt install bridge-utils -y >/dev/null 2>&1

echo "[+] Creating br0 bridge..."
ip link add br0 type bridge 2>/dev/null
ip link set br0 up
ip link set $NIC master br0

echo "[+] Configuring Host Netplan..."
cat >/etc/netplan/01-lxc-public.yaml <<EOF
network:
  version: 2
  renderer: networkd
  ethernets:
    $NIC:
      dhcp4: false
  bridges:
    br0:
      addresses:
        - $PUBIP/24
      nameservers:
        addresses: [1.1.1.1, 8.8.8.8]
      gateway4: $GATEWAY
      interfaces:
        - $NIC
EOF

echo "[+] Applying netplan..."
netplan apply

echo "[+] Setting LXC profile to bridged..."
lxc profile set default devices.eth0.nictype=bridged
lxc profile set default devices.eth0.parent=br0

echo "[+] Enter container name:"
read CNAME

echo "[+] Applying public IP inside container..."

lxc exec $CNAME -- bash -c "cat >/etc/netplan/50-cloud-init.yaml <<EOF
network:
  version: 2
  ethernets:
    eth0:
      dhcp4: no
      addresses:
        - $PUBIP/32
      gateway4: $GATEWAY
      nameservers:
        addresses: [1.1.1.1, 8.8.8.8]
EOF"

lxc exec $CNAME -- netplan apply

echo "[✔] DONE — Container $CNAME अब Public IPv4 $PUBIP पर चल रहा है!"
echo "[✔] SSH Example: ssh ubuntu@$PUBIP"
