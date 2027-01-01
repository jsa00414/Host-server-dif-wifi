#!/bin/bash
# Keep the rack display VM online when the home router is unreachable.
# The Proxmox host NATs this VM onto whichever WAN it is using.
set -u
HOST_GW=192.168.8.162
LAN_GW=192.168.8.1

# A cached ICMP redirect can keep sending the portal through a gateway that
# is no longer on this LAN.
ip route flush cache 2>/dev/null || true
sysctl -w net.ipv4.conf.all.accept_redirects=0 >/dev/null 2>&1 || true
sysctl -w net.ipv4.conf.eth0.accept_redirects=0 >/dev/null 2>&1 || true

if ping -c 1 -W 2 "$LAN_GW" >/dev/null 2>&1; then
  ip route del default via "$HOST_GW" dev eth0 2>/dev/null || true
  ip route replace default via "$LAN_GW" dev eth0
else
  ip route del default via "$LAN_GW" dev eth0 2>/dev/null || true
  ip route replace default via "$HOST_GW" dev eth0
fi
