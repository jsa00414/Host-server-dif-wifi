#!/usr/bin/env bash
# Fix iPhone USB access on Proxmox: usbmuxd needs write to the USB device node.
# Symptom: lsusb shows iPhone, but idevice_id fails / journal says LIBUSB_ERROR_ACCESS.
set -euo pipefail

install -d /etc/udev/rules.d
cat >/etc/udev/rules.d/39-usbmuxd.rules <<'EOF'
# ServerManager: allow usbmuxd access to Apple Mobile devices
SUBSYSTEM=="usb", ATTR{idVendor}=="05ac", MODE="0664", GROUP="usbmux", TAG+="uaccess"
EOF

getent group usbmux >/dev/null || groupadd -r usbmux
if ! getent passwd usbmux >/dev/null; then
  useradd -r -g usbmux -d /var/lib/usbmux -s /usr/sbin/nologin usbmux
fi

udevadm control --reload
udevadm trigger -c add -s usb || true

# Fix currently attached Apple nodes immediately
for d in /sys/bus/usb/devices/*; do
  [[ -f "$d/idVendor" ]] || continue
  [[ "$(cat "$d/idVendor")" == "05ac" ]] || continue
  bus=$(cat "$d/busnum")
  dev=$(cat "$d/devnum")
  node=$(printf /dev/bus/usb/%03d/%03d "$bus" "$dev")
  if [[ -e "$node" ]]; then
    chgrp usbmux "$node" || true
    chmod 0664 "$node" || true
    echo "fixed $node"
  fi
done

systemctl stop usbmuxd 2>/dev/null || true
pkill -9 usbmuxd 2>/dev/null || true
sleep 1
systemctl reset-failed usbmuxd 2>/dev/null || true
systemctl restart usbmuxd
sleep 1
systemctl is-active usbmuxd
idevice_id -l || true
echo "If pair fails: unlock the iPhone and tap Trust This Computer, then: idevicepair pair"
