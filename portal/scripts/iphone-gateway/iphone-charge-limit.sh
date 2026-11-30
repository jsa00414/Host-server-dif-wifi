#!/bin/bash
# Cut USB VBUS to the jailbroken iPhone once it reaches STOP_PCT, and turn
# VBUS back on only when a short probe reads START_PCT or below.
# The host xHCI hub has no per-port power switching (uhubctl finds nothing),
# so this writes the port's sysfs "disable" node. That drops the device, which
# also drops the SMS and SSH tunnels until the next probe or until charging resumes.
#
# Touch /var/lib/iphone-charge/force-on to keep the port powered (jailbreak, updates).
# DFU (05ac:1227), recovery (05ac:1281), and a running palera1n are never touched.
set -u

STOP_PCT="${STOP_PCT:-50}"
START_PCT="${START_PCT:-30}"
STATE_DIR=/var/lib/iphone-charge
PORT_FILE="$STATE_DIR/port"
STATE_FILE="$STATE_DIR/state"
LOG=/var/log/iphone-charge.log
WAIT_SECS="${WAIT_SECS:-25}"

log() {
  echo "$(date -Is) $*" >> "$LOG"
}

mkdir -p "$STATE_DIR"
touch "$LOG"
chmod 600 "$LOG" "$STATE_DIR" 2>/dev/null || true

if [ -f "$STATE_DIR/force-on" ]; then
  log "force-on is set; not cutting USB power"
  if [ -f "$PORT_FILE" ]; then
    port=$(cat "$PORT_FILE" 2>/dev/null || true)
    if [ -n "$port" ] && [ -f "$port/disable" ]; then
      echo 0 > "$port/disable" 2>/dev/null || true
    fi
  fi
  echo charge > "$STATE_FILE"
  exit 0
fi

if pgrep -x palera1n >/dev/null 2>&1; then
  log "palera1n is running; not touching USB power"
  exit 0
fi

if lsusb -d 05ac:1227 2>/dev/null | grep -q .; then
  log "iPhone is in DFU; not touching USB power"
  exit 0
fi
if lsusb -d 05ac:1281 2>/dev/null | grep -q .; then
  log "iPhone is in recovery; not touching USB power"
  exit 0
fi

# Print the stable sysfs port directory for a normal-mode iPhone (05ac:12a8).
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

read_capacity() {
  local out cap
  out=$(ideviceinfo -q com.apple.mobile.battery 2>/dev/null) || return 1
  cap=$(printf '%s\n' "$out" | awk -F': ' '/^BatteryCurrentCapacity:/ { print $2; exit }')
  case "$cap" in
    ''|*[!0-9]*) return 1 ;;
  esac
  printf '%s\n' "$cap"
}

cut_power() {
  local port=$1
  if [ ! -f "$port/disable" ]; then
    log "no disable node at $port"
    return 1
  fi
  echo 1 > "$port/disable"
  printf '%s\n' "$port" > "$PORT_FILE"
  echo rest > "$STATE_FILE"
  log "USB power off at ${port} (stop at ${STOP_PCT}%)"
}

probe() {
  local port=$1 cap="" i=0 new=""
  if [ ! -f "$port/disable" ]; then
    log "saved port $port is gone; leaving state alone"
    return 0
  fi
  echo 0 > "$port/disable"
  while [ "$i" -lt "$WAIT_SECS" ]; do
    if lsusb -d 05ac:12a8 2>/dev/null | grep -q .; then
      cap=$(read_capacity) && break
    fi
    i=$((i + 1))
    sleep 1
  done
  if [ -z "$cap" ]; then
    log "probe could not read the battery; leaving USB power on"
    echo charge > "$STATE_FILE"
    return 0
  fi
  log "probe battery ${cap}%"
  if [ "$cap" -le "$START_PCT" ]; then
    echo charge > "$STATE_FILE"
    new=$(find_iphone_port || true)
    [ -n "$new" ] && printf '%s\n' "$new" > "$PORT_FILE"
    log "battery ${cap}% is at or below ${START_PCT}%; charging"
    return 0
  fi
  new=$(find_iphone_port || true)
  [ -n "$new" ] && port=$new
  cut_power "$port"
  log "battery ${cap}% is still above ${START_PCT}%; USB power off again"
}

port=$(find_iphone_port || true)
if [ -n "$port" ]; then
  cap=$(read_capacity || true)
  if [ -z "${cap:-}" ]; then
    log "iPhone is present but the battery reading failed; leaving USB power on"
    exit 0
  fi
  printf '%s\n' "$port" > "$PORT_FILE"
  log "battery ${cap}% on ${port}"
  if [ "$cap" -ge "$STOP_PCT" ]; then
    cut_power "$port"
  else
    echo charge > "$STATE_FILE"
    log "battery ${cap}% is below ${STOP_PCT}%; charging"
  fi
  exit 0
fi

state=""
[ -f "$STATE_FILE" ] && state=$(cat "$STATE_FILE" 2>/dev/null || true)
saved=""
[ -f "$PORT_FILE" ] && saved=$(cat "$PORT_FILE" 2>/dev/null || true)
if [ "$state" = "rest" ] && [ -n "$saved" ]; then
  probe "$saved"
fi
exit 0
