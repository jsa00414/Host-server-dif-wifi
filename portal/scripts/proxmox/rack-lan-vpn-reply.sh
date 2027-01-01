#!/bin/bash
# Proxmox now shares the rack router LAN with its own OpenVPN client.
# VPN clients reach 192.168.8.162 through that router, but the host's
# 10.9.0.0/24 tunnel route would otherwise swallow the replies.
set -eu

LAN_GW="${RACK_LAN_GW:-192.168.8.1}"
TABLE=50
MARK=50

ip route replace 10.9.0.0/24 via "$LAN_GW" dev vmbr0 table "$TABLE"
iptables -t mangle -C PREROUTING -i vmbr0 -s 10.9.0.0/24 -j CONNMARK --set-mark "$MARK" 2>/dev/null \
  || iptables -t mangle -A PREROUTING -i vmbr0 -s 10.9.0.0/24 -j CONNMARK --set-mark "$MARK"
iptables -t mangle -C OUTPUT -j CONNMARK --restore-mark 2>/dev/null \
  || iptables -t mangle -A OUTPUT -j CONNMARK --restore-mark
ip rule show | grep -q "lookup $TABLE" || ip rule add fwmark "$MARK" lookup "$TABLE" pref "$TABLE"
