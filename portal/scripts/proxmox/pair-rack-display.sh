#!/usr/bin/env bash
# Pair the rack display kiosk with the portal's 6-digit rack code sign-in.
# Run on the VPS as root. Re-running issues a new device token and keeps the code.
#   sudo bash pair-rack-display.sh
set -euo pipefail

PVE="${PROXMOX_HOST:-192.168.8.162}"
RACK_IP="${RACK_DISPLAY_IP:-192.168.8.195}"
PIN_FILE="${RACK_PIN_PATH:-/opt/servermanager/panel/rack-pin.json}"

[[ "$(id -u)" -eq 0 ]] || { echo "run as root on the VPS" >&2; exit 1; }

token="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"

printf '%s' "$token" | python3 -c '
import hashlib, json, os, sys
from pathlib import Path
path = Path(sys.argv[1])
try:
    data = json.loads(path.read_text())
except (OSError, ValueError):
    data = {}
data["device_hash"] = hashlib.sha256(sys.stdin.buffer.read()).hexdigest()
path.parent.mkdir(parents=True, exist_ok=True)
tmp = path.with_suffix(".tmp")
tmp.write_text(json.dumps(data))
os.chmod(tmp, 0o600)
tmp.replace(path)
' "$PIN_FILE"

printf '%s\n' "$token" | ssh -o BatchMode=yes "root@${PVE}" \
  "ssh -i /root/.ssh/rack_display_ed25519 -o BatchMode=yes rack@${RACK_IP} \
   'umask 077; mkdir -p ~/.config; cat > ~/.config/rack-device; sudo systemctl restart lightdm'"

echo "rack display paired"
