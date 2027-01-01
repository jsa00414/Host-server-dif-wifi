#!/bin/bash
# If the normal LAN path to the VPS stays down, turn on the iPhone hotspot,
# power-cycle USB, take a lease, and prefer that link. When the LAN path
# returns, put the default route back on the LAN.
# The probe is bound to vmbr0, so it still tests the home connection while
# traffic is going out through the phone.
set -u

TETHER=/usr/local/sbin/iphone-usb-tether.sh
DIR=/var/lib/iphone-tether
LOG=/var/log/iphone-tether.log
STATE=$DIR/watch.state
LAN_IF="${LAN_IF:-vmbr0}"
LAN_GW="${LAN_GW:-192.168.8.1}"
PROBE_HOST="${PROBE_HOST:-74.208.76.213}"
PROBE_PORT="${PROBE_PORT:-8443}"
FAIL_NEED="${FAIL_NEED:-3}"
OK_NEED="${OK_NEED:-2}"
COOLDOWN="${COOLDOWN:-90}"

mkdir -p "$DIR"
touch "$LOG"
chmod 700 "$DIR"
chmod 600 "$LOG" 2>/dev/null || true

# flock -o closes the lock fd before the script runs, so dhclient cannot
# inherit it and hold the lock after this process exits.
if [ "${1:-}" != "--" ]; then
  flock -n -o "$DIR/watch.lock" "$0" -- || exit 0
  exit 0
fi

log() { echo "$(date -Is) watch: $*" >> "$LOG"; }

read_state() {
  down=0
  up=0
  mode=lan
  last_attempt=0
  [ -f "$STATE" ] || return 0
  # shellcheck disable=SC1090
  . "$STATE"
}

write_state() {
  cat > "$STATE" <<EOF
down=$down
up=$up
mode=$mode
last_attempt=$last_attempt
EOF
}

lan_up() {
  python3 - "$LAN_IF" "$PROBE_HOST" "$PROBE_PORT" <<'PY'
import socket, sys
iface, host, port = sys.argv[1], sys.argv[2], int(sys.argv[3])
s = socket.socket()
s.settimeout(4)
try:
    s.setsockopt(socket.SOL_SOCKET, 25, iface.encode() + b"\0")
    s.connect((host, port))
except Exception:
    sys.exit(1)
finally:
    s.close()
PY
}

usb_ready() {
  local iface gw
  iface=$(cat "$DIR/iface" 2>/dev/null || true)
  gw=$(cat "$DIR/gateway" 2>/dev/null || true)
  [ -n "$iface" ] && [ -n "$gw" ] || return 1
  ip -4 addr show dev "$iface" 2>/dev/null | grep -q . || return 1
  ip -br link show "$iface" 2>/dev/null | grep -q LOWER_UP
}

prefer_usb() {
  local iface gw
  iface=$(cat "$DIR/iface")
  gw=$(cat "$DIR/gateway")
  ip route del default via "$LAN_GW" dev "$LAN_IF" 2>/dev/null || true
  ip route replace default via "$LAN_GW" dev "$LAN_IF" metric 200 onlink
  ip route replace default via "$gw" dev "$iface" metric 10
  log "default via $gw dev $iface (LAN kept at metric 200)"
}

prefer_lan() {
  local iface gw
  iface=$(cat "$DIR/iface" 2>/dev/null || true)
  gw=$(cat "$DIR/gateway" 2>/dev/null || true)
  if [ -n "$iface" ] && [ -n "$gw" ]; then
    ip route del default via "$gw" dev "$iface" metric 10 2>/dev/null || true
    ip route del default via "$gw" dev "$iface" 2>/dev/null || true
  fi
  clear_vpn
  ip route del default via "$LAN_GW" dev "$LAN_IF" metric 200 2>/dev/null || true
  ip route replace default via "$LAN_GW" dev "$LAN_IF" onlink
  log "default back via $LAN_GW dev $LAN_IF"
}

# The phone link can be up while the phone itself has no internet.
# The OpenVPN tunnel to the VPS still carries traffic in that case.
usb_online() {
  local iface
  iface=$(cat "$DIR/iface" 2>/dev/null || true)
  [ -n "$iface" ] || return 1
  ping -c 1 -W 2 -I "$iface" 1.1.1.1 >/dev/null 2>&1
}

vpn_ready() {
  ip -4 addr show dev tun0 2>/dev/null | grep -q 'inet 10\.9\.0\.20' || return 1
  ping -c 1 -W 2 -I tun0 10.9.0.1 >/dev/null 2>&1
}

prefer_vpn() {
  ip route replace default via 10.9.0.1 dev tun0 metric 5
  iptables -t nat -C POSTROUTING -s 192.168.8.0/24 -o tun0 -j MASQUERADE 2>/dev/null ||
    iptables -t nat -A POSTROUTING -s 192.168.8.0/24 -o tun0 -j MASQUERADE
  log "default via VPN (phone link has no internet)"
}

clear_vpn() {
  ip route del default via 10.9.0.1 dev tun0 metric 5 2>/dev/null || true
  iptables -t nat -D POSTROUTING -s 192.168.8.0/24 -o tun0 -j MASQUERADE 2>/dev/null || true
}

read_state
if lan_up; then
  up=$((up + 1))
  down=0
  if [ "$mode" != "lan" ] && [ "$up" -ge "$OK_NEED" ]; then
    prefer_lan
    mode=lan
  fi
  write_state
  exit 0
fi

down=$((down + 1))
up=0
log "LAN path down ($down/$FAIL_NEED)"
if [ "$down" -lt "$FAIL_NEED" ]; then
  write_state
  exit 0
fi

now=$(date +%s)
if usb_ready && usb_online; then
  clear_vpn
  prefer_usb
  mode=usb
  write_state
  exit 0
fi

if vpn_ready; then
  if usb_ready; then
    prefer_usb
  fi
  prefer_vpn
  mode=vpn
  write_state
  exit 0
fi

if usb_ready && [ "$mode" = "usb" ]; then
  prefer_usb
  write_state
  exit 0
fi

if [ $((now - last_attempt)) -lt "$COOLDOWN" ]; then
  log "waiting for cooldown before another hotspot cycle"
  write_state
  exit 0
fi

last_attempt=$now
write_state
log "starting hotspot and USB power cycle"
if "$TETHER" on >> "$LOG" 2>&1 && usb_ready; then
  prefer_usb
  mode=usb
else
  log "hotspot cycle did not produce a lease"
fi
write_state
