#!/bin/bash
# The palera1n jailbreak dies when the iPhone restarts. This cannot be made
# to survive a reboot. Once the phone is in DFU, run palera1n -l and keep USB
# power on until the jailbreak answers again.
set -u

STATE_DIR=/var/lib/iphone-charge
MARK="$STATE_DIR/needs-jailbreak"
SEEN="$STATE_DIR/stock-since"
FAIL="$STATE_DIR/palera1n-fail"
PORT_FILE="$STATE_DIR/port"
LOG=/var/log/iphone-rejailbreak.log
GRACE="${GRACE:-20}"
SSH=(
  ssh -n -i /root/.ssh/iphone_ed25519
  -o IdentitiesOnly=yes -o BatchMode=yes
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
  -o ConnectTimeout=5 -p 2222 mobile@127.0.0.1
)

log() { echo "$(date -Is) $*" >> "$LOG"; }

mkdir -p "$STATE_DIR"
touch "$LOG"
chmod 600 "$LOG" 2>/dev/null || true
exec 8>"$STATE_DIR/rejailbreak.lock"
flock -n 8 || exit 0

enable_saved_port() {
  local port=""
  [ -f "$PORT_FILE" ] && port=$(cat "$PORT_FILE" 2>/dev/null || true)
  if [ -n "$port" ] && [ -f "$port/disable" ]; then
    echo 0 > "$port/disable" || true
  fi
}

jailbreak_up() {
  "${SSH[@]}" 'echo JB_OK' 2>/dev/null | grep -q JB_OK
}

if pgrep -x palera1n >/dev/null 2>&1; then
  echo dfu > "$MARK"
  exit 0
fi

if lsusb -d 05ac:1227 2>/dev/null | grep -q .; then
  echo dfu > "$MARK"
  enable_saved_port
  now=$(date +%s)
  if [ -f "$FAIL" ]; then
    fail_at=$(stat -c %Y "$FAIL" 2>/dev/null || echo 0)
    if [ $((now - fail_at)) -lt 120 ]; then
      exit 0
    fi
  fi
  log "DFU detected; running palera1n -l"
  if timeout 480 palera1n -l -S >> "$LOG" 2>&1; then
    rm -f "$FAIL" "$SEEN"
    log "palera1n finished"
  else
    touch "$FAIL"
    log "palera1n failed; will try again in 2 minutes if the phone is still in DFU"
  fi
  exit 0
fi

if lsusb -d 05ac:1281 2>/dev/null | grep -q .; then
  echo recovery > "$MARK"
  enable_saved_port
  exit 0
fi

if lsusb -d 05ac:12a8 2>/dev/null | grep -q .; then
  if jailbreak_up; then
    rm -f "$MARK" "$SEEN" "$FAIL"
    exit 0
  fi
  now=$(date +%s)
  if [ ! -f "$SEEN" ]; then
    echo "$now" > "$SEEN"
    exit 0
  fi
  since=$(cat "$SEEN" 2>/dev/null || echo "$now")
  case "$since" in
    ''|*[!0-9]*) since=$now ;;
  esac
  if [ $((now - since)) -ge "$GRACE" ]; then
    if [ ! -f "$MARK" ]; then
      log "iPhone is on without the jailbreak. DFU: hold Power+Home, release Power, keep holding Home."
    fi
    echo stock > "$MARK"
    enable_saved_port
  fi
  exit 0
fi

rm -f "$SEEN"
exit 0
