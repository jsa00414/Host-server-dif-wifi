#!/bin/bash
# Turn on the iPhone Personal Hotspot over SSH, power-cycle its USB port,
# and take a DHCP lease on the USB Ethernet NIC.
#   iphone-usb-tether.sh on
#   iphone-usb-tether.sh status
# The lease stays on the USB NIC. The LAN default route is left alone.
# Phone root password: one line in /root/.iphone-root-pass (mode 600).
# Requires Personal Hotspot to be allowed on the phone (the Settings toggle
# must not be greyed out) and the phone plugged into this host.
set -u

STATE_DIR=/var/lib/iphone-charge
TETHER_DIR=/var/lib/iphone-tether
LOG=/var/log/iphone-tether.log
PASS=/root/.iphone-root-pass
HOOK=/usr/local/sbin/iphone-tether-dhclient.sh
FALLBACK_PORT=/sys/devices/pci0000:00/0000:00:14.0/usb1/1-0:1.0/usb1-port8
PORT_FILE="$STATE_DIR/port"
SSH_OPTS="-o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o PreferredAuthentications=password -o PubkeyAuthentication=no"

cmd="${1:-on}"
PORT_PATH=""
PORT_DISABLED=0

log() {
  echo "$(date -Is) $*" | tee -a "$LOG"
}

mkdir -p "$STATE_DIR" "$TETHER_DIR"
touch "$LOG"
chmod 600 "$LOG" 2>/dev/null || true
chmod 700 "$TETHER_DIR"

if [ "${1:-}" != "--" ]; then
  flock -n -o "$TETHER_DIR/lock" "$0" -- "${1:-on}" || { log "tether already running"; exit 0; }
  exit 0
fi
shift
cmd="${1:-on}"

cleanup() {
  if [ "$PORT_DISABLED" = 1 ] && [ -n "$PORT_PATH" ] && [ -f "$PORT_PATH/disable" ]; then
    echo 0 > "$PORT_PATH/disable" || true
    PORT_DISABLED=0
    log "USB port re-enabled after an interrupted cycle"
  fi
}
trap cleanup EXIT

find_iphone_port() {
  local d vendor product
  for d in /sys/bus/usb/devices/[0-9]*-[0-9]*; do
    [ -f "$d/idVendor" ] && [ -f "$d/idProduct" ] && [ -e "$d/port" ] || continue
    vendor=$(cat "$d/idVendor")
    product=$(cat "$d/idProduct")
    if [ "$vendor" = "05ac" ] && [ "$product" = "12a8" ]; then
      readlink -f "$d/port"
      return 0
    fi
  done
  return 1
}

saved_port() {
  local port=""
  [ -f "$PORT_FILE" ] && port=$(cat "$PORT_FILE" 2>/dev/null || true)
  if [ -n "$port" ] && [ -f "$port/disable" ]; then
    printf '%s\n' "$port"
    return 0
  fi
  if [ -f "$FALLBACK_PORT/disable" ]; then
    printf '%s\n' "$FALLBACK_PORT"
    return 0
  fi
  return 1
}

iface_name() {
  local d drv
  for d in /sys/class/net/enx*; do
    [ -d "$d" ] || continue
    drv=$(basename "$(readlink -f "$d/device/driver" 2>/dev/null)" 2>/dev/null || true)
    if [ "$drv" = "ipheth" ]; then
      basename "$d"
      return 0
    fi
  done
  return 1
}

wait_ssh() {
  local i=0
  systemctl start iphone-ssh-tunnel.service 2>/dev/null || true
  while [ "$i" -lt 25 ]; do
    if timeout 2 bash -c 'echo > /dev/tcp/127.0.0.1/2222' 2>/dev/null; then
      return 0
    fi
    i=$((i + 1))
    sleep 1
  done
  return 1
}

hotspot_on() {
  timeout --kill-after=5 25 sshpass -f "$PASS" ssh $SSH_OPTS -p 2222 root@127.0.0.1 'python3 -' <<'PY'
import plistlib, subprocess, sys
p = "/var/mobile/Library/Preferences/com.apple.MobileInternetSharing.plist"
d = plistlib.load(open(p, "rb"))
if int(d.get("State", 0)) == 1023 and int(d.get("UState", 0)) == 1023:
    print("already-on")
    sys.exit(0)
d["State"] = 1023
d["UState"] = 1023
plistlib.dump(d, open(p, "wb"), fmt=plistlib.FMT_BINARY)
r = subprocess.run(["launchctl", "kickstart", "-k", "system/com.apple.MobileInternetSharing"])
print("enabled", r.returncode)
sys.exit(r.returncode)
PY
}

cycle_port() {
  local port
  port=$(find_iphone_port || true)
  if [ -z "$port" ]; then
    port=$(saved_port || true)
  fi
  [ -n "$port" ] && [ -f "$port/disable" ] || return 1
  printf '%s\n' "$port" > "$PORT_FILE"
  PORT_PATH=$port
  log "power-cycling $port"
  PORT_DISABLED=1
  (
    flock 8
    echo 1 > "$port/disable"
    sleep 4
    echo 0 > "$port/disable"
  ) 8>"$STATE_DIR/lock"
  PORT_DISABLED=0
}

wait_link() {
  local i=0 name flags
  while [ "$i" -lt 45 ]; do
    if lsusb -d 05ac:12a8 >/dev/null 2>&1; then
      name=$(iface_name || true)
      if [ -n "$name" ]; then
        ip link set "$name" up 2>/dev/null || true
        flags=$(ip -br link show "$name" 2>/dev/null || true)
        case "$flags" in
          *LOWER_UP*)
            printf '%s\n' "$name"
            return 0
            ;;
        esac
      fi
    fi
    i=$((i + 1))
    sleep 1
  done
  return 1
}

allow_hook() {
  local local_profile=/etc/apparmor.d/local/usr.sbin.dhclient
  [ -f "$local_profile" ] || return 0
  grep -q "iphone-tether-dhclient.sh" "$local_profile" && return 0
  printf '%s\n' "/usr/local/sbin/iphone-tether-dhclient.sh Uxr," >> "$local_profile"
  apparmor_parser -r /etc/apparmor.d/usr.sbin.dhclient >/dev/null 2>&1 || true
}

take_lease() {
  local iface=$1
  allow_hook
  pkill -9 -f "dhclient .*${iface}" 2>/dev/null || true
  sleep 1
  timeout --kill-after=5 20 dhclient -1 -v -sf "$HOOK" "$iface"
}

status() {
  local iface addr gw
  iface=$(iface_name || true)
  addr=$(cat "$TETHER_DIR/address" 2>/dev/null || true)
  gw=$(cat "$TETHER_DIR/gateway" 2>/dev/null || true)
  if [ -n "$iface" ]; then
    ip -4 -br addr show "$iface"
  else
    echo "no ipheth interface"
  fi
  echo "saved address=${addr:-none} gateway=${gw:-none}"
  ip route show default | head -1
}

case "$cmd" in
  status)
    status
    ;;
  on)
    [ -f "$PASS" ] || { echo "missing $PASS" >&2; exit 1; }
    [ -x "$HOOK" ] || { echo "missing $HOOK" >&2; exit 1; }
    wait_ssh || { log "phone SSH tunnel is down"; exit 1; }
    log "enabling personal hotspot"
    hotspot_on || { log "hotspot enable failed"; exit 1; }
    cycle_port || { log "could not find the iPhone USB port"; exit 1; }
    iface=$(wait_link) || { log "USB link did not come up"; exit 1; }
    log "link up on $iface, requesting a lease"
    take_lease "$iface" || { log "DHCP failed on $iface"; exit 1; }
    log "lease $(cat "$TETHER_DIR/address" 2>/dev/null) via $(cat "$TETHER_DIR/gateway" 2>/dev/null) on $iface"
    status
    ;;
  *)
    echo "usage: iphone-usb-tether.sh on | status" >&2
    exit 2
    ;;
esac
