#!/bin/bash
# Give the Plex container a path to the internet through the Proxmox VPN
# when the physical LAN port cannot reach the router.
set -euo pipefail

PLEX_IP=192.168.8.161
HOST_IP=192.168.8.162
VPN_IP=10.9.0.20
TABLE=161

sysctl -w net.ipv4.ip_forward=1 >/dev/null

if ! ip -4 addr show dev tun0 2>/dev/null | grep -q "inet ${VPN_IP}/"; then
  echo "plex-egress: tun0 has no ${VPN_IP} yet" >&2
  exit 0
fi

sysctl -w net.ipv4.conf.tun0.rp_filter=2 >/dev/null

if ! ip rule show | grep -q "from ${PLEX_IP}/32 lookup ${TABLE}"; then
  ip rule add from "${PLEX_IP}/32" lookup "${TABLE}" priority "${TABLE}"
fi
ip route replace default via 10.9.0.1 dev tun0 table "${TABLE}"

if ! iptables -t nat -C POSTROUTING -s "${PLEX_IP}/32" -o tun0 -j SNAT --to-source "${VPN_IP}" 2>/dev/null; then
  iptables -t nat -A POSTROUTING -s "${PLEX_IP}/32" -o tun0 -j SNAT --to-source "${VPN_IP}"
fi

if pct status 101 2>/dev/null | grep -q running; then
  pct exec 101 -- ip route replace default via "${HOST_IP}" dev eth0
fi
