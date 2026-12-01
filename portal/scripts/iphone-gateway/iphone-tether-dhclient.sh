#!/bin/bash
# dhclient hook for the iPhone USB hotspot NIC.
# Installs the leased address on that interface only. It does not replace
# the host default route or resolv.conf, so the LAN stays the primary path.
set -u
reason="${reason:-${1:-}}"
case "$reason" in
  BOUND|RENEW|REBIND|REBOOT)
    [ -n "${interface:-}" ] && [ -n "${new_ip_address:-}" ] && [ -n "${new_subnet_mask:-}" ] || exit 0
    prefix=$(python3 -c 'import ipaddress,sys; print(ipaddress.IPv4Network("0.0.0.0/"+sys.argv[1]).prefixlen)' "$new_subnet_mask") || exit 0
    ip addr replace "${new_ip_address}/${prefix}" dev "$interface"
    mkdir -p /var/lib/iphone-tether
    chmod 700 /var/lib/iphone-tether
    printf '%s\n' "$new_ip_address" > /var/lib/iphone-tether/address
    printf '%s\n' "${new_routers:-}" > /var/lib/iphone-tether/gateway
    printf '%s\n' "$interface" > /var/lib/iphone-tether/iface
    ;;
  EXPIRE|FAIL|RELEASE|STOP)
    [ -n "${interface:-}" ] || exit 0
    ip addr flush dev "$interface" 2>/dev/null || true
    ;;
esac
exit 0
