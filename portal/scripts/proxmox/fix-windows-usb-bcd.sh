#!/usr/bin/env bash
# Repair BCD on the Norelsys Windows-clone USB so it UEFI-boots.
# Run on the Proxmox/Lenovo host while the stick is plugged in
# (boot the INTERNAL disk / Proxmox — not the USB itself).
#
# Stick: usb-NORELSYS_1081_*  (EFI SYSTEM + NTFS Windows)
#
# Does an offline BCD GUID rewrite (clone source disk/part → this stick)
# plus EFI/Boot/bootx64.efi sync. Prefer this over a full bcdboot pass when
# no authenticated Windows session is available.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUID_FIX="${SCRIPT_DIR}/fix-windows-usb-bcd-guids.py"

DISK_BY_ID="$(ls -1 /dev/disk/by-id/usb-NORELSYS_1081_*-0:0 2>/dev/null | head -1 || true)"
if [[ -z "${DISK_BY_ID}" ]]; then
  echo "Norelsys USB not found under /dev/disk/by-id/usb-NORELSYS_1081_*" >&2
  ls -la /dev/disk/by-id/usb-* 2>/dev/null || true
  exit 1
fi
DISK="$(readlink -f "$DISK_BY_ID")"
EFI_PART="${DISK}1"
WIN_PART="${DISK}3"
if [[ ! -b "$EFI_PART" || ! -b "$WIN_PART" ]]; then
  EFI_PART="${DISK}p1"
  WIN_PART="${DISK}p3"
fi
if [[ ! -b "$EFI_PART" || ! -b "$WIN_PART" ]]; then
  echo "Expected partitions ${DISK}1 (EFI) and ${DISK}3 (Windows)" >&2
  lsblk "$DISK"
  exit 1
fi

# GPT unique GUIDs (PARTUUID) + disk GUID (PTUUID)
DISK_GUID="$(blkid -s PTUUID -o value "$DISK" 2>/dev/null | head -1 | tr '[:lower:]' '[:upper:]')"
if [[ -z "${DISK_GUID}" ]]; then
  DISK_GUID="$(sgdisk -p "$DISK" 2>/dev/null | awk -F': ' '/Disk identifier \(GUID\)/{print toupper($2); exit}')"
fi
EFI_GUID="$(lsblk -no PARTUUID "$EFI_PART" | head -1 | tr '[:lower:]' '[:upper:]')"
WIN_GUID="$(lsblk -no PARTUUID "$WIN_PART" | head -1 | tr '[:lower:]' '[:upper:]')"
if [[ -z "${DISK_GUID}" || -z "${EFI_GUID}" || -z "${WIN_GUID}" ]]; then
  echo "Could not read GPT GUIDs for $DISK" >&2
  exit 1
fi

MNT_EFI="$(mktemp -d /tmp/usb-efi.XXXXXX)"
MNT_WIN="$(mktemp -d /tmp/usb-win.XXXXXX)"
cleanup() {
  umount "$MNT_EFI" 2>/dev/null || true
  umount "$MNT_WIN" 2>/dev/null || true
  rmdir "$MNT_EFI" "$MNT_WIN" 2>/dev/null || true
}
trap cleanup EXIT

# Ensure nothing else holds the stick (e.g. prior inspect mounts / VM usb)
if command -v qm >/dev/null 2>&1; then
  for slot in usb0 usb1 usb2 usb3 usb4 usb5; do
    if qm config 100 2>/dev/null | grep -qiE "^${slot}:.*2537:108"; then
      qm set 100 -delete "$slot" >/dev/null || true
      sleep 1
    fi
  done
fi
umount "$EFI_PART" 2>/dev/null || true
umount "$WIN_PART" 2>/dev/null || true

mount "$EFI_PART" "$MNT_EFI"
mount -t ntfs3 -o rw "$WIN_PART" "$MNT_WIN" 2>/dev/null \
  || mount -t ntfs-3g -o rw "$WIN_PART" "$MNT_WIN"

echo "DISK=$DISK guid=$DISK_GUID"
echo "EFI=$EFI_PART guid=$EFI_GUID -> $MNT_EFI"
echo "WIN=$WIN_PART guid=$WIN_GUID -> $MNT_WIN"
ls -la "$MNT_EFI/EFI/Microsoft/Boot" 2>/dev/null | head || true
ls -la "$MNT_EFI/EFI/Boot" 2>/dev/null | head || true
test -d "$MNT_WIN/Windows/System32" || { echo "No Windows\\System32 on USB" >&2; exit 1; }
test -f "$MNT_EFI/EFI/Microsoft/Boot/BCD" || { echo "No EFI\\Microsoft\\Boot\\BCD" >&2; exit 1; }

if [[ -f "$MNT_EFI/EFI/Microsoft/Boot/bootmgfw.efi" ]]; then
  mkdir -p "$MNT_EFI/EFI/Boot"
  cp -f "$MNT_EFI/EFI/Microsoft/Boot/bootmgfw.efi" "$MNT_EFI/EFI/Boot/bootx64.efi"
  echo "Synced EFI/Boot/bootx64.efi from bootmgfw.efi"
fi

if [[ ! -f "$GUID_FIX" ]]; then
  echo "Missing $GUID_FIX" >&2
  exit 1
fi
python3 "$GUID_FIX" \
  --bcd "$MNT_EFI/EFI/Microsoft/Boot/BCD" \
  --disk-guid "$DISK_GUID" \
  --efi-guid "$EFI_GUID" \
  --win-guid "$WIN_GUID"

README="$MNT_WIN/USB_CLONE_README.txt"
cat >"$README" <<EOF
Cloned from Lenovo Windows NVMe to this Norelsys USB (~118GB).
BCD device GUIDs were rewritten offline to this stick's GPT IDs
(Windows part ${WIN_GUID}, EFI part ${EFI_GUID}, disk ${DISK_GUID}).
EFI\\Boot\\bootx64.efi synced from bootmgfw.efi.

Boot: UEFI only → USB HDD / UEFI OS (or EFI USB Device).
Secure Boot may need to be off if the clone's keys differ.

If it still fails, from ANY working Windows (admin cmd):
  diskpart → assign X: = USB NTFS Windows, Y: = USB FAT SYSTEM
  bcdboot X:\\Windows /s Y: /f UEFI
EOF
echo "Updated $README"

sync
echo "Done. Unplug and boot the target PC from this USB (UEFI)."
