#!/bin/bash
# USB power to the iPhone stays off until something needs the phone.
#   iphone-charge-limit.sh on [seconds]   enable the port and keep it until the lease ends
#   iphone-charge-limit.sh off            drop the need lease and cut power, unless a charge window is open
#   iphone-charge-limit.sh idle           timer: cut power when nothing needs the phone
#   iphone-charge-limit.sh charge-check   every 5 hours: if the battery is under 30%, leave power on until the next check
# Touch /var/lib/iphone-charge/force-on to keep the port powered (jailbreak, updates).
# DFU (05ac:1227), recovery (05ac:1281), and a running palera1n are never powered off.
set -u

STATE_DIR=/var/lib/iphone-charge
PORT_FILE="$STATE_DIR/port"
UNTIL_FILE="$STATE_DIR/until"
CHARGE_UNTIL_FILE="$STATE_DIR/charge-until"
LOG=/var/log/iphone-charge.log
WAIT_SECS="${WAIT_SECS:-30}"
FLOOR_PCT="${FLOOR_PCT:-30}"
CHARGE_FOR="${CHARGE_FOR:-18000}"
FALLBACK_PORT=/sys/devices/pci0000:00/0000:00:14.0/usb1/1-0:1.0/usb1-port8

cmd="${1:-idle}"
hold="${2:-20}"

log() {
  echo "$(date -Is) $*" >> "$LOG"
}

mkdir -p "$STATE_DIR"
touch "$LOG"
chmod 600 "$LOG" 2>/dev/null || true
exec 9>"$STATE_DIR/lock"
flock 9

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

remember_port() {
  local port
  port=$(find_iphone_port || true)
  if [ -n "$port" ]; then
    printf '%s\n' "$port" > "$PORT_FILE"
    printf '%s\n' "$port"
  fi
}

hands_off() {
  if [ -f "$STATE_DIR/force-on" ] || [ -f "$STATE_DIR/needs-jailbreak" ]; then
    return 0
  fi
  if pgrep -x palera1n >/dev/null 2>&1; then
    return 0
  fi
  if lsusb -d 05ac:1227 2>/dev/null | grep -q .; then
    return 0
  fi
  if lsusb -d 05ac:1281 2>/dev/null | grep -q .; then
    return 0
  fi
  return 1
}

epoch_active() {
  local file=$1 until now
  [ -f "$file" ] || return 1
  until=$(cat "$file" 2>/dev/null || echo 0)
  case "$until" in
    ''|*[!0-9]*) return 1 ;;
  esac
  now=$(date +%s)
  [ "$until" -gt "$now" ]
}

lease_active() { epoch_active "$UNTIL_FILE"; }
charge_lease_active() { epoch_active "$CHARGE_UNTIL_FILE"; }

read_capacity() {
  local out cap
  out=$(ideviceinfo -q com.apple.mobile.battery 2>/dev/null) || return 1
  cap=$(printf '%s\n' "$out" | awk -F': ' '/^BatteryCurrentCapacity:/ { print $2; exit }')
  case "$cap" in
    ''|*[!0-9]*) return 1 ;;
  esac
  printf '%s\n' "$cap"
}

enable_port() {
  local port=$1
  [ -f "$port/disable" ] || return 1
  echo 0 > "$port/disable"
}

disable_port() {
  local port=$1
  [ -f "$port/disable" ] || return 1
  echo 1 > "$port/disable"
}

wait_phone() {
  local i=0
  while [ "$i" -lt "$WAIT_SECS" ]; do
    if lsusb -d 05ac:12a8 2>/dev/null | grep -q . && idevice_id -l 2>/dev/null | grep -q .; then
      return 0
    fi
    i=$((i + 1))
    sleep 1
  done
  return 1
}

ensure_on() {
  local port
  port=$(saved_port || true)
  [ -n "$port" ] && enable_port "$port" || true
}

cut_now() {
  local port new
  new=$(find_iphone_port || true)
  if [ -n "$new" ]; then
    printf '%s\n' "$new" > "$PORT_FILE"
    port=$new
  else
    port=$(saved_port || true)
  fi
  if [ -n "$port" ] && disable_port "$port"; then
    log "USB power off (not needed)"
  fi
}

case "$cmd" in
  on)
    case "$hold" in
      ''|*[!0-9]*) hold=20 ;;
    esac
    if [ "$hold" -lt 5 ]; then hold=5; fi
    if [ "$hold" -gt 180 ]; then hold=180; fi
    if hands_off; then
      ensure_on
      log "on requested during jailbreak or force-on; power left on"
      wait_phone
      exit $?
    fi
    ensure_on
    if ! wait_phone; then
      log "iPhone did not enumerate within ${WAIT_SECS}s"
      exit 1
    fi
    remember_port >/dev/null || true
    echo $(( $(date +%s) + hold )) > "$UNTIL_FILE"
    # iproxy notices the phone a moment after usbmuxd does.
    sleep 2
    log "USB power on for ${hold}s"
    exit 0
    ;;
  off|release)
    if hands_off; then
      log "off skipped (jailbreak or force-on)"
      exit 0
    fi
    echo 0 > "$UNTIL_FILE"
    if charge_lease_active; then
      log "off deferred; charging until the next battery check"
      exit 0
    fi
    echo idle > "$STATE_DIR/reason"
    cut_now
    exit 0
    ;;
  charge-check)
    if hands_off; then
      log "battery check skipped (jailbreak or force-on)"
      exit 0
    fi
    case "$FLOOR_PCT" in
      ''|*[!0-9]*) FLOOR_PCT=30 ;;
    esac
    case "$CHARGE_FOR" in
      ''|*[!0-9]*) CHARGE_FOR=18000 ;;
    esac
    ensure_on
    if ! wait_phone; then
      log "battery check: iPhone did not enumerate within ${WAIT_SECS}s"
      exit 1
    fi
    remember_port >/dev/null || true
    sleep 2
    cap=$(read_capacity || true)
    if [ -z "${cap:-}" ]; then
      log "battery check: reading failed"
      if lease_active || charge_lease_active; then
        exit 0
      fi
      echo idle > "$STATE_DIR/reason"
      cut_now
      exit 1
    fi
    printf '%s\n' "$cap" > "$STATE_DIR/battery"
    if [ "$cap" -lt "$FLOOR_PCT" ]; then
      echo $(( $(date +%s) + CHARGE_FOR )) > "$CHARGE_UNTIL_FILE"
      echo charge > "$STATE_DIR/reason"
      log "battery ${cap}% is under ${FLOOR_PCT}%; leaving USB power on until the next check"
      exit 0
    fi
    echo 0 > "$CHARGE_UNTIL_FILE"
    if lease_active; then
      log "battery ${cap}% is at least ${FLOOR_PCT}%; a text or call still has the port"
      exit 0
    fi
    echo idle > "$STATE_DIR/reason"
    cut_now
    log "battery ${cap}% is at least ${FLOOR_PCT}%; USB power off until needed or the next check"
    exit 0
    ;;
  idle)
    if hands_off; then
      ensure_on
      exit 0
    fi
    if lease_active || charge_lease_active; then
      exit 0
    fi
    port=$(saved_port || true)
    if [ -n "$port" ] && [ "$(cat "$port/disable" 2>/dev/null || echo 1)" != "1" ]; then
      cut_now
    elif lsusb -d 05ac:12a8 2>/dev/null | grep -q .; then
      cut_now
    fi
    exit 0
    ;;
  *)
    echo "usage: iphone-charge-limit.sh on [seconds] | off | idle | charge-check" >&2
    exit 2
    ;;
esac
