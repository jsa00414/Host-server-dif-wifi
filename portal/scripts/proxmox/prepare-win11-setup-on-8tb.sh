#!/usr/bin/env bash
# Build a Windows 11 Setup partition on free space at the end of /dev/sda
# (Seagate 8TB), inject inbox storage/USB packages into boot.wim via
# $WinPEDriver$, and register an EFI boot entry "Win11 Setup 8TB".
#
# Leaves sda1 LVM untouched. Creates/replaces sda2 (~16GiB FAT32 ESP/Setup).
# Remaining free space after sda2 is the intended Windows install target.
set -euo pipefail

ISO="${ISO:-/var/lib/vz/template/iso/Win11_25H2_English_x64_v2.iso}"
DISK="${DISK:-/dev/sda}"
SETUP_PART="${SETUP_PART:-${DISK}2}"
SETUP_SIZE="${SETUP_SIZE:-16G}"
# First free sector after sda1 on this host's current layout
START_SECTOR="${START_SECTOR:-13480568832}"
WORK="${WORK:-/var/tmp/win11-setup-8tb}"
LOG="${LOG:-/var/tmp/win11-setup-8tb.log}"

mkdir -p "$WORK"
exec > >(tee -a "$LOG") 2>&1

echo "=== $(date -Is) prepare Win11 Setup on ${DISK} free space ==="
command -v wimlib-imagex >/dev/null
command -v sgdisk >/dev/null
command -v mkfs.vfat >/dev/null

case "$SETUP_PART" in
  *1) echo "REFUSING setup partition path that looks like LVM sda1"; exit 2 ;;
esac

umount /mnt/winsetup 2>/dev/null || true
umount /mnt/iso 2>/dev/null || true
mkdir -p /mnt/winsetup /mnt/iso "$WORK/drivers"

mountpoint -q /mnt/iso || mount -o loop,ro "$ISO" /mnt/iso

echo "=== Extract inbox storage/USB driver packages from install.wim (Pro index 6) ==="
rm -rf "$WORK/extract" "$WORK/drivers"
mkdir -p "$WORK/extract" "$WORK/drivers"
wimlib-imagex extract /mnt/iso/sources/install.wim 6 \
  'Windows/System32/DriverStore/FileRepository/mshdc.inf*' \
  'Windows/System32/DriverStore/FileRepository/amdsata.inf*' \
  'Windows/System32/DriverStore/FileRepository/stornvme.inf*' \
  'Windows/System32/DriverStore/FileRepository/usbstor.inf*' \
  'Windows/System32/DriverStore/FileRepository/uaspstor.inf*' \
  'Windows/System32/DriverStore/FileRepository/usb.inf*' \
  'Windows/System32/DriverStore/FileRepository/usbhub3.inf*' \
  'Windows/System32/DriverStore/FileRepository/usbxhci.inf*' \
  'Windows/System32/DriverStore/FileRepository/usbport.inf*' \
  'Windows/System32/DriverStore/FileRepository/amdsbs.inf*' \
  --dest-dir "$WORK/extract" --no-acls
find "$WORK/extract" -iname '*.inf' | while read -r inf; do
  dir=$(dirname "$inf")
  base=$(basename "$dir")
  mkdir -p "$WORK/drivers/$base"
  cp -a "$dir"/. "$WORK/drivers/$base/"
done

echo "=== Inject \$WinPEDriver\$ into boot.wim (indices 1 and 2) ==="
cp -f /mnt/iso/sources/boot.wim "$WORK/boot.wim"
for idx in 1 2; do
  {
    printf 'delete --force /\$WinPEDriver\$\n'
    printf 'add %s /\$WinPEDriver\$\n' "$WORK/drivers"
    for sys in storahci.sys amdsata.sys atapi.sys ataport.sys pciide.sys intelide.sys \
               stornvme.sys usbstor.sys uaspstor.sys usbxhci.sys usbhub3.sys usbccgp.sys; do
      f=$(find "$WORK/drivers" -iname "$sys" 2>/dev/null | head -1 || true)
      if [[ -n "${f:-}" ]]; then
        printf 'add %s /Windows/System32/drivers/%s\n' "$f" "$sys"
      fi
    done
  } >"$WORK/upd.txt"
  wimlib-imagex update "$WORK/boot.wim" "$idx" <"$WORK/upd.txt"
done

echo "=== Create/format ${SETUP_PART} (${SETUP_SIZE}) as ESP ==="
# Delete existing partition 2 only if it is our setup slice (not LVM)
if lsblk -nro NAME "${DISK}2" >/dev/null 2>&1; then
  sgdisk -d 2 "$DISK" || true
fi
sgdisk -n "2:${START_SECTOR}:+${SETUP_SIZE}" -t 2:ef00 -c 2:"win11setup" "$DISK"
partprobe "$DISK"
sleep 2
mkfs.vfat -F32 -n WIN11SETUP "$SETUP_PART"
mount "$SETUP_PART" /mnt/winsetup

echo "=== Populate Setup media ==="
mkdir -p /mnt/winsetup/EFI/Boot /mnt/winsetup/EFI/Microsoft/Boot \
  /mnt/winsetup/sources /mnt/winsetup/boot \
  /mnt/winsetup/\$WinPEDriver\$ /mnt/winsetup/Drivers
cp -f /mnt/iso/bootmgfw.efi /mnt/winsetup/EFI/Microsoft/Boot/bootmgfw.efi
cp -f /mnt/iso/bootmgfw.efi /mnt/winsetup/EFI/Boot/bootx64.efi
cp -r /mnt/iso/efi/microsoft/boot/. /mnt/winsetup/EFI/Microsoft/Boot/
cp -f /mnt/iso/efi/microsoft/boot/bcd /mnt/winsetup/EFI/Microsoft/Boot/BCD
cp -r /mnt/iso/boot/. /mnt/winsetup/boot/
cp -f /mnt/iso/bootmgr.efi /mnt/winsetup/bootmgr.efi 2>/dev/null || true
cp -f /mnt/iso/bootmgfw.efi /mnt/winsetup/bootmgfw.efi 2>/dev/null || true
rsync -a --no-owner --no-group --exclude='install.wim' --exclude='install.esd' \
  /mnt/iso/sources/ /mnt/winsetup/sources/
if [[ ! -f /mnt/winsetup/sources/install.swm ]]; then
  wimlib-imagex split /mnt/iso/sources/install.wim /mnt/winsetup/sources/install.swm 3800
fi
cp -f "$WORK/boot.wim" /mnt/winsetup/sources/boot.wim
cp -r "$WORK/drivers"/. /mnt/winsetup/\$WinPEDriver\$/
cp -r "$WORK/drivers"/. /mnt/winsetup/Drivers/
sync

echo "=== EFI boot entry ==="
for id in $(efibootmgr | sed -n 's/^Boot\([0-9A-F]*\).*Win11 Setup.*/\1/p'); do
  efibootmgr -b "$id" -B || true
done
efibootmgr -c -d "$DISK" -p 2 -l '\EFI\Microsoft\Boot\bootmgfw.efi' -L 'Win11 Setup 8TB'
efibootmgr -t 10
NEW=$(efibootmgr | sed -n 's/^Boot\([0-9A-F]*\).*Win11 Setup 8TB.*/\1/p' | head -1)
efibootmgr -n "$NEW"
efibootmgr -o "${NEW},0001,0002"
efibootmgr | head -12

umount /mnt/winsetup
umount /mnt/iso
echo "DONE: reboot to 'Win11 Setup 8TB'. Install into remaining free space on ${DISK}; do not wipe LVM ${DISK}1."
