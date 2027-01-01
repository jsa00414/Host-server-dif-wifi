#!/usr/bin/env bash
# Fresh Windows 11 Pro onto bare-metal GPT slices of /dev/sda:
#   sda2 EFI (FAT32), sda3 MSR (untouched), sda4 Windows (NTFS)
# Leaves sda1 LVM (tu/vm-100-disk-0) alone.
set -euo pipefail

ISO="${ISO:-/var/lib/vz/template/iso/Win11_25H2_English_x64_v2.iso}"
WIN_PART="${WIN_PART:-/dev/sda4}"
EFI_PART="${EFI_PART:-/dev/sda2}"
WIM_INDEX="${WIM_INDEX:-6}" # Windows 11 Pro
WORK="${WORK:-/var/tmp/win11-fresh}"
LOG="${LOG:-/var/tmp/win11-fresh.log}"

OVMF_CODE="${OVMF_CODE:-/usr/share/pve-edk2-firmware/OVMF_CODE_4M.fd}"
OVMF_VARS_TEMPLATE="${OVMF_VARS_TEMPLATE:-/usr/share/pve-edk2-firmware/OVMF_VARS_4M.fd}"

mkdir -p "$WORK"
exec > >(tee -a "$LOG") 2>&1

echo "=== $(date -Is) fresh Windows 11 Pro install ==="
echo "ISO=$ISO index=$WIM_INDEX win=$WIN_PART efi=$EFI_PART"

# Safety: refuse if LVM partition path is targeted
case "$WIN_PART$EFI_PART" in
  *sda1*) echo "REFUSING to touch sda1/LVM"; exit 2 ;;
esac

command -v wimlib-imagex >/dev/null
command -v mkfs.ntfs >/dev/null
command -v mkfs.vfat >/dev/null
command -v qemu-system-x86_64 >/dev/null
command -v xorriso >/dev/null || apt-get install -y xorriso

# Ensure nothing holds the Windows/EFI partitions
umount "$WIN_PART" 2>/dev/null || true
umount "$EFI_PART" 2>/dev/null || true
swapoff -a 2>/dev/null || true

echo "=== Format EFI + Windows partitions (LVM untouched) ==="
wipefs -a "$EFI_PART"
wipefs -a "$WIN_PART"
mkfs.vfat -F32 -n SYSTEM "$EFI_PART"
# quick format; large partition
mkfs.ntfs -f -L Windows "$WIN_PART"

echo "=== Apply install.wim (Windows 11 Pro) ==="
mkdir -p /mnt/iso /mnt/win /mnt/efi
mountpoint -q /mnt/iso || mount -o loop,ro "$ISO" /mnt/iso
mount -t ntfs3 -o rw "$WIN_PART" /mnt/win
wimlib-imagex apply /mnt/iso/sources/install.wim "$WIM_INDEX" /mnt/win
sync
# marker used by WinPE bcdboot script to find the ESP
mount -t vfat -o rw "$EFI_PART" /mnt/efi
mkdir -p /mnt/efi/EFI/Boot /mnt/efi/EFI/Microsoft/Boot
echo "fresh-esp" >/mnt/efi/FreshEFI.flag
umount /mnt/efi
umount /mnt/win

echo "=== Build WinPE ISO with auto bcdboot ==="
rm -rf "$WORK/pe" "$WORK/boot.wim" "$WORK/winpe-bcdboot.iso"
mkdir -p "$WORK/pe/sources" \
  "$WORK/pe/EFI/Boot" \
  "$WORK/pe/EFI/Microsoft/Boot" \
  "$WORK/pe/boot"
cp -a /mnt/iso/efi/boot/bootx64.efi "$WORK/pe/EFI/Boot/"
cp -a /mnt/iso/efi/microsoft/boot/. "$WORK/pe/EFI/Microsoft/Boot/"
# Optional BIOS boot files if present
if [[ -f /mnt/iso/boot/etfsboot.com ]]; then
  cp -a /mnt/iso/boot/etfsboot.com "$WORK/pe/boot/"
fi
cp -a /mnt/iso/boot/bootfix.dll "$WORK/pe/boot/" 2>/dev/null || true
cp -a /mnt/iso/sources/boot.wim "$WORK/boot.wim"

# Inject startnet.cmd into WinPE (image 1) via wimupdate
cat >"$WORK/startnet.cmd" <<'CMD'
@echo off
wpeinit
ping -n 4 127.0.0.1 >nul

set WINDRV=
set EFIDRV=
for %%d in (C D E F G H I J K L) do (
  if exist %%d:\Windows\System32\ntoskrnl.exe set WINDRV=%%d
)
for %%d in (C D E F G H I J K L) do (
  if exist %%d:\FreshEFI.flag set EFIDRV=%%d
)

echo WINDRV=%WINDRV% EFIDRV=%EFIDRV%
if "%WINDRV%"=="" goto fail
if "%EFIDRV%"=="" goto fail

bcdboot %WINDRV%:\Windows /s %EFIDRV%: /f UEFI
if errorlevel 1 goto fail
echo OK> %EFIDRV%:\bcdboot-ok.txt
goto done

:fail
echo FAIL WINDRV=%WINDRV% EFIDRV=%EFIDRV%> X:\bcdboot-fail.txt
if not "%EFIDRV%"=="" echo FAIL> %EFIDRV%:\bcdboot-fail.txt

:done
wpeutil shutdown
CMD
printf 'add %s /Windows/System32/startnet.cmd\n' "$WORK/startnet.cmd" | wimupdate "$WORK/boot.wim" 1
cp -a "$WORK/boot.wim" "$WORK/pe/sources/boot.wim"

xorriso -as mkisofs -o "$WORK/winpe-bcdboot.iso" \
  -e EFI/Microsoft/Boot/efisys_noprompt.bin -no-emul-boot \
  -isohybrid-gpt-basdat \
  -V "WINPE_BCDBOOT" \
  "$WORK/pe"

echo "=== QEMU WinPE bcdboot (IDE, OVMF) ==="
cp -f "$OVMF_VARS_TEMPLATE" "$WORK/OVMF_VARS.fd"
# Detach partitions from kernel use
umount "$WIN_PART" 2>/dev/null || true
umount "$EFI_PART" 2>/dev/null || true

qemu-system-x86_64 \
  -name winpe-bcdboot \
  -machine q35,accel=kvm \
  -cpu host \
  -m 4096 \
  -smp 2 \
  -drive if=pflash,format=raw,unit=0,readonly=on,file="$OVMF_CODE" \
  -drive if=pflash,format=raw,unit=1,file="$WORK/OVMF_VARS.fd" \
  -device ahci,id=ahci0 \
  -drive file="$WORK/winpe-bcdboot.iso",media=cdrom,readonly=on,if=none,id=cd0 \
  -device ide-cd,drive=cd0,bus=ahci0.0,bootindex=0 \
  -drive file="$WIN_PART",format=raw,if=none,id=windisk,cache=none \
  -device ide-hd,drive=windisk,bus=ahci0.1,bootindex=1 \
  -drive file="$EFI_PART",format=raw,if=none,id=efidisk,cache=none \
  -device ide-hd,drive=efidisk,bus=ahci0.2,bootindex=2 \
  -display none \
  -vga std \
  -serial file:"$WORK/qemu-serial.log" \
  -monitor none \
  -no-reboot

echo "=== Verify bcdboot result ==="
mount -t vfat -o rw "$EFI_PART" /mnt/efi
if [[ -f /mnt/efi/bcdboot-ok.txt ]]; then
  echo "bcdboot OK"
  cat /mnt/efi/bcdboot-ok.txt
else
  echo "bcdboot FAILED — see $WORK/qemu-serial.log and ESP flags"
  ls -la /mnt/efi || true
  exit 3
fi
find /mnt/efi/EFI -type f | head -40
umount /mnt/efi

echo "=== Register UEFI boot entry ==="
# Prefer existing Windows 11 HDD entry if present; else create
if efibootmgr | grep -q 'Windows 11 HDD'; then
  BOOTNUM=$(efibootmgr | awk -F'[* ]' '/Windows 11 HDD/{print $1}' | sed 's/Boot//')
  efibootmgr -b "$BOOTNUM" -B || true
fi
efibootmgr -c -d /dev/sda -p 2 -L 'Windows 11 HDD' -l '\EFI\Microsoft\Boot\bootmgfw.efi'
WINBOOT=$(efibootmgr | awk -F'[* ]' '/Windows 11 HDD/{print $1}' | sed 's/Boot//' | head -1)
# Keep proxmox as fallback after Windows
PROX=$(efibootmgr | awk -F'[* ]' '/\* proxmox$/{print $1}' | sed 's/Boot//' | head -1)
if [[ -n "$WINBOOT" && -n "$PROX" ]]; then
  efibootmgr -o "${WINBOOT},${PROX}"
else
  efibootmgr -o "${WINBOOT}"
fi
efibootmgr | head -12

umount /mnt/iso 2>/dev/null || true
echo "=== $(date -Is) DONE — reboot to Windows OOBE ==="
