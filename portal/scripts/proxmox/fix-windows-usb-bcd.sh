#!/usr/bin/env bash
# Repair BCD on the Norelsys Windows-clone USB so it UEFI-boots.
# Run on the Proxmox/Lenovo host while the stick is plugged in
# (boot the INTERNAL disk / Proxmox — not the USB itself).
#
# Stick: usb-NORELSYS_1081_*  (EFI SYSTEM + NTFS Windows)
set -euo pipefail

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
  # nvme-style / parted naming
  EFI_PART="${DISK}p1"
  WIN_PART="${DISK}p3"
fi
if [[ ! -b "$EFI_PART" || ! -b "$WIN_PART" ]]; then
  echo "Expected partitions ${DISK}1 (EFI) and ${DISK}3 (Windows)" >&2
  lsblk "$DISK"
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

mount "$EFI_PART" "$MNT_EFI"
mount -t ntfs3 -o rw "$WIN_PART" "$MNT_WIN" 2>/dev/null \
  || mount -t ntfs-3g -o rw "$WIN_PART" "$MNT_WIN"

echo "DISK=$DISK"
echo "EFI=$EFI_PART -> $MNT_EFI"
echo "WIN=$WIN_PART -> $MNT_WIN"
ls -la "$MNT_EFI/EFI/Microsoft/Boot" 2>/dev/null | head || true
ls -la "$MNT_EFI/EFI/Boot" 2>/dev/null | head || true
test -d "$MNT_WIN/Windows/System32" || { echo "No Windows\\System32 on USB" >&2; exit 1; }

# Prefer a Windows guest with the USB passed through + bcdboot.
# Fallback: ensure default UEFI boot file exists (bootmgfw copy).
if [[ -f "$MNT_EFI/EFI/Microsoft/Boot/bootmgfw.efi" ]]; then
  mkdir -p "$MNT_EFI/EFI/Boot"
  cp -f "$MNT_EFI/EFI/Microsoft/Boot/bootmgfw.efi" "$MNT_EFI/EFI/Boot/bootx64.efi"
  echo "Synced EFI/Boot/bootx64.efi from bootmgfw.efi"
fi

# Write helper for a running Windows (any PC) — definitive BCD rebuild.
README="$MNT_WIN/USB_CLONE_README.txt"
cat >"$README" <<'EOF'
Cloned from Lenovo Windows NVMe to this USB (~118GB).
Method: file-level copy (EFI + C:). pagefile/hiber/swap skipped.

THIS STICK NEEDS A BCD REBUILD if it will not boot.

From ANY working Windows (admin cmd), with this USB plugged in:

  diskpart
    list vol
    (assign letter X: to the USB NTFS "Windows" volume)
    (assign letter Y: to the USB FAT "SYSTEM" EFI volume)
    exit

  bcdboot X:\Windows /s Y: /f UEFI

Then reboot and F12 → UEFI: USB HDD / UEFI OS.
Lenovo BIOS: UEFI Only; move USB HDD out of Excluded into Primary Boot Sequence.
EOF
echo "Updated $README"

# If a Windows VM is available with USB controller, attempt bcdboot there.
if command -v qm >/dev/null 2>&1; then
  echo "Proxmox present — pass the stick into a Windows VM and run bcdboot if needed."
  echo "Example (VM 100): after USB is visible as X:/Y: inside guest:"
  echo "  bcdboot X:\\Windows /s Y: /f UEFI"
fi

sync
echo "Done. Reboot target PC from USB after bcdboot from a working Windows."
