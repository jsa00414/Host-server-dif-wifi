#!/bin/bash
# Start Plex CT 101 even when the NAS CIFS share is down.
# An autofs mount at /mnt/plex-nas counts as a mountpoint, but LXC still
# refuses to start when that share cannot be reached. Replace it with a
# real directory, then mount the share only if the NAS answers.
set -u

NAS_MNT=/mnt/plex-nas
USB_MNT=/mnt/plex-usb
USB_UUID=9C8A241B8A23F086
NAS_AUTOMOUNT='mnt-plex\x2dnas.automount'

nas_is_cifs() {
  [[ "$(findmnt -n -o FSTYPE --mountpoint "$NAS_MNT" 2>/dev/null || true)" == "cifs" ]]
}

if ! mountpoint -q "$USB_MNT"; then
  ntfsfix -d -b "/dev/disk/by-uuid/$USB_UUID" >/tmp/plex-usb-ntfsfix.log 2>&1 || true
  mount "$USB_MNT" >/tmp/plex-usb-mount.log 2>&1 \
    || ntfs-3g -o remove_hiberfile,recover,force,uid=0,gid=0,umask=0022 \
         "/dev/disk/by-uuid/$USB_UUID" "$USB_MNT" >>/tmp/plex-usb-mount.log 2>&1 || true
fi

# Clear a stuck NAS automount so the bind mount has a real directory.
if ! nas_is_cifs; then
  systemctl stop "$NAS_AUTOMOUNT" >/dev/null 2>&1 || true
  umount -l "$NAS_MNT" >/dev/null 2>&1 || true
  mkdir -p "$NAS_MNT"
  chmod 755 "$NAS_MNT"
  # Best effort: bring the share back if the NAS is online.
  if mount "$NAS_MNT" >/tmp/plex-nas-mount.log 2>&1; then
    systemctl start "$NAS_AUTOMOUNT" >/dev/null 2>&1 || true
  fi
fi

if ! mountpoint -q "$USB_MNT"; then
  echo "plex-usb not mounted; skipping CT start" >&2
  exit 0
fi

sleep 2
if ! pct status 101 2>/dev/null | grep -q running; then
  pct start 101
fi
