#!/bin/bash
# If the iPhone is plugged in but SSH over iproxy is down, restart usbmuxd
# and the USB tunnels. usbmuxd can keep a stale "unconfigured" device after
# a host reboot or cable glitch; a restart clears it.
set -euo pipefail

STATE_DIR=/var/lib/iphone-charge
LOCK="$STATE_DIR/mux-watch.lock"
COOLDOWN_FILE="$STATE_DIR/mux-watch-last"
LOG=/var/log/iphone-usb-mux-watch.log
COOLDOWN="${COOLDOWN:-60}"
SSH=(
  ssh -n -i /root/.ssh/iphone_ed25519
  -o IdentitiesOnly=yes -o BatchMode=yes
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
  -o ConnectTimeout=5 -p 2222 mobile@127.0.0.1
)

mkdir -p "$STATE_DIR"
touch "$LOG"
chmod 600 "$LOG" 2>/dev/null || true
exec 8>"$LOCK"
flock -n 8 || exit 0

log() { echo "$(date -Is) $*" | tee -a "$LOG" >/dev/null; }

if ! lsusb -d 05ac:12a8 2>/dev/null | grep -q .; then
  exit 0
fi

if "${SSH[@]}" 'echo MUX_OK' 2>/dev/null | grep -q MUX_OK; then
  exit 0
fi

now=$(date +%s)
if [ -f "$COOLDOWN_FILE" ]; then
  last=$(cat "$COOLDOWN_FILE" 2>/dev/null || echo 0)
  case "$last" in
    ''|*[!0-9]*) last=0 ;;
  esac
  if [ $((now - last)) -lt "$COOLDOWN" ]; then
    exit 0
  fi
fi

echo "$now" > "$COOLDOWN_FILE"
log "iPhone USB present but SSH down; restarting usbmuxd and tunnels"
systemctl restart usbmuxd.service
sleep 2
systemctl restart iphone-ssh-tunnel.service iphone-sms-tunnel.service iphone-squid-tunnel.service 2>/dev/null || true
sleep 2
if "${SSH[@]}" 'echo MUX_OK' 2>/dev/null | grep -q MUX_OK; then
  log "SSH restored"
  exit 0
fi
log "SSH still down after usbmuxd restart"
exit 0
