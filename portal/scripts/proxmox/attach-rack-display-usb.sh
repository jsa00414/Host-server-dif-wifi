#!/usr/bin/env bash
# Pass a USB-A to HDMI display adapter through to the rack display VM.
# Leaves the HDMI capture dongle on win11-hdmi alone.
#   bash attach-rack-display-usb.sh
set -euo pipefail

VMID="${RACK_DISPLAY_VMID:-105}"
STATE="/var/lib/rack-display/usb-id"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "run as root on the Proxmox host" >&2
  exit 1
fi
qm status "$VMID" >/dev/null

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

# Use the first free usb slot.
slot=""
for n in 0 1 2 3; do
  if ! qm config "$VMID" | grep -q "^usb${n}:"; then
    slot="usb${n}"
    break
  fi
done
[[ -n "$slot" ]] || { echo "no free USB slot on VM $VMID" >&2; exit 1; }

qm set "$VMID" "-${slot}" "host=${id},usb3=1"
echo "$id" > "$STATE"
echo "passed $id through to VM $VMID as $slot"
