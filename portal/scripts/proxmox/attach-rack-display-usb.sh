#!/usr/bin/env bash
# Pass a USB-A to HDMI display adapter and the rack touchscreen through to the rack display VM.
# Leaves the HDMI capture dongle on win11-hdmi alone.
#   bash attach-rack-display-usb.sh
set -euo pipefail

VMID="${RACK_DISPLAY_VMID:-105}"
STATE="/var/lib/rack-display/usb-id"
TOUCH_ID="${RACK_TOUCH_ID:-222a:0001}"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "run as root on the Proxmox host" >&2
  exit 1
fi
qm status "$VMID" >/dev/null

attach() {
  local id="$1" slot="" n
  for n in 0 1 2 3 4; do
    if ! qm config "$VMID" | grep -q "^usb${n}:"; then
      slot="usb${n}"
      break
    fi
  done
  [[ -n "$slot" ]] || { echo "no free USB slot on VM $VMID" >&2; exit 1; }
  qm set "$VMID" "-${slot}" "host=${id},usb3=1"
  echo "passed $id through to VM $VMID as $slot"
}

# ILITEK touchscreen on the rack panel.
if lsusb -d "$TOUCH_ID" >/dev/null 2>&1 && ! qm config "$VMID" | grep -q "host=${TOUCH_ID}"; then
  attach "$TOUCH_ID"
fi

# Display adapters, not capture devices. 345f:2131 is the HDMI capture dongle.
mapfile -t found < <(lsusb | awk '
  {
    id=$6
    split(id, p, ":")
    vend=tolower(p[1]); prod=tolower(p[2])
    display=0
    if (vend=="17e9" || vend=="0711") display=1
    if (vend=="534d" && (prod=="6021" || prod=="0821")) display=1
    if (vend=="345f" && (prod=="9132" || prod=="9133" || prod=="9135")) display=1
    if (vend=="1d5c" && prod=="2000") display=1
    if (display) print id
  }')

if [[ "${#found[@]}" -eq 0 ]]; then
  echo "no USB HDMI display adapter is plugged in"
  exit 0
fi
if [[ "${#found[@]}" -gt 1 ]]; then
  echo "more than one USB display adapter is plugged in:" >&2
  printf '%s\n' "${found[@]}" >&2
  exit 1
fi

id="${found[0]}"
mkdir -p /var/lib/rack-display
if qm config "$VMID" | grep -q "host=${id}"; then
  echo "VM $VMID already has $id"
  echo "$id" > "$STATE"
  exit 0
fi

attach "$id"
echo "$id" > "$STATE"
