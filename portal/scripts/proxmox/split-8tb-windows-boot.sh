#!/usr/bin/env bash
# Bare-metal Windows on the last ~1TiB of the Seagate 8TB (/dev/sda).
#
# Layout after conversion:
#   sda1  ~6.3TiB  LVM PV for VG tu (VM data, e.g. tu-hdd:vm-100-disk-0)
#   sda2  259MiB   EFI SYSTEM
#   sda3  16MiB    MSR
#   sda4  ~1024GiB Windows NTFS
#
# Clones from the Norelsys USB (usb-NORELSYS_1081_*), rewrites BCD GUIDs for
# this disk, syncs EFI/Boot/bootx64.efi, and registers UEFI boot entry
# "Windows 11 HDD" first. Does NOT attach this install to any VM.
set -euo pipefail

DISK="${DISK:-/dev/sda}"
GUID_FIX="${GUID_FIX:-$(cd "$(dirname "$0")" && pwd)/fix-windows-usb-bcd-guids.py}"
USB_BY_ID="$(ls -1 /dev/disk/by-id/usb-NORELSYS_1081_*-0:0 2>/dev/null | head -1 || true)"
[[ -n "$USB_BY_ID" ]] || { echo "Norelsys USB not found" >&2; exit 1; }
USB="$(readlink -f "$USB_BY_ID")"

if [[ ! -b ${DISK}2 || ! -b ${DISK}4 ]]; then
  echo "Expected ${DISK}2 (EFI) and ${DISK}4 (Windows). Partition the disk first." >&2
  exit 1
fi

echo "Cloning EFI ${USB}1 -> ${DISK}2"
dd if="${USB}1" of="${DISK}2" bs=4M status=progress conv=fsync oflag=direct
echo "Cloning NTFS ${USB}3 -> ${DISK}4"
ntfsclone -f --overwrite "${DISK}4" "${USB}3"
ntfsfix -d "${DISK}4" || true
ntfsresize -f "${DISK}4"

DISK_GUID=$(blkid -s PTUUID -o value "$DISK" | tr '[:lower:]' '[:upper:]')
EFI_GUID=$(lsblk -no PARTUUID "${DISK}2" | head -1 | tr '[:lower:]' '[:upper:]')
WIN_GUID=$(lsblk -no PARTUUID "${DISK}4" | head -1 | tr '[:lower:]' '[:upper:]')
MNT=$(mktemp -d /tmp/winefi.XXXXXX)
cleanup() { umount "$MNT" 2>/dev/null || true; rmdir "$MNT" 2>/dev/null || true; }
trap cleanup EXIT
mount "${DISK}2" "$MNT"
python3 "$GUID_FIX" --bcd "$MNT/EFI/Microsoft/Boot/BCD" \
  --disk-guid "$DISK_GUID" --efi-guid "$EFI_GUID" --win-guid "$WIN_GUID"
mkdir -p "$MNT/EFI/Boot"
cp -f "$MNT/EFI/Microsoft/Boot/bootmgfw.efi" "$MNT/EFI/Boot/bootx64.efi"
rm -f "$MNT/EFI/Microsoft/Boot/BCD.LOG"
: >"$MNT/EFI/Microsoft/Boot/BCD.LOG1"
: >"$MNT/EFI/Microsoft/Boot/BCD.LOG2"
sync

efibootmgr -c -d "$DISK" -p 2 -L "Windows 11 HDD" \
  -l '\EFI\Microsoft\Boot\bootmgfw.efi' || true
WIN=$(efibootmgr | awk '/Windows 11 HDD/{print $1}' | head -1 | tr -d '*Boot')
[[ -n "$WIN" ]] && efibootmgr -o "${WIN},0001,0002" || true
efibootmgr | head -15
echo "Done. Reboot and pick Windows 11 HDD (or leave it first in BootOrder)."
