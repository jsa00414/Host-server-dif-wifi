#!/bin/bash
# Start Plex CT 101 even when the NAS CIFS share is down.
# A broken autofs point for /mnt/plex-nas makes LXC refuse to start;
# replace it with a real empty directory and keep going with USB media.
set -u

NAS_MNT=/mnt/plex-nas
USB_MNT=/mnt/plex-usb
USB_UUID=9C8A241B8A23F086

if ! mountpoint -q "$USB_MNT"; then
  ntfsfix -d -b "/dev/disk/by-uuid/$USB_UUID" >/tmp/plex-usb-ntfsfix.log 2>&1 || true
  mount "$USB_MNT" >/tmp/plex-usb-mount.log 2>&1 \
    || ntfs-3g -o remove_hiberfile,recover,force,uid=0,gid=0,umask=0022 \
         "/dev/disk/by-uuid/$USB_UUID" "$USB_MNT" >>/tmp/plex-usb-mount.log 2>&1 || true
fi

# Clear a stuck NAS automount so the bind mount has a real directory.
if ! mountpoint -q "$NAS_MNT"; then
  systemctl stop 'mnt-plex\x2dnas.automount' >/dev/null 2>&1 || true
  umount -l "$NAS_MNT" >/dev/null 2>&1 || true
  mkdir -p "$NAS_MNT"
  chmod 755 "$NAS_MNT"
  # Best effort: bring the share back if the NAS is online.
  mount "$NAS_MNT" >/tmp/plex-nas-mount.log 2>&1 || true
fi

if ! mountpoint -q "$USB_MNT"; then
  echo "plex-usb not mounted; skipping CT start" >&2
  exit 0
fi

sleep 2
if ! pct status 101 2>/dev/null | grep -q running; then
  pct start 101
fi
