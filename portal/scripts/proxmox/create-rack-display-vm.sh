#!/usr/bin/env bash
# Small Debian VM for the 10-inch rack display.
# The USB-A to HDMI cable is passed through later, after it is plugged in.
#   bash create-rack-display-vm.sh
set -euo pipefail

VMID="${RACK_DISPLAY_VMID:-105}"
NAME="${RACK_DISPLAY_NAME:-rack-display}"
MEM_MB="${RACK_DISPLAY_MEM_MB:-2048}"
CORES="${RACK_DISPLAY_CORES:-2}"
DISK_GB="${RACK_DISPLAY_DISK_GB:-20}"
STORAGE="${RACK_DISPLAY_STORAGE:-local-lvm}"
BRIDGE="${RACK_DISPLAY_BRIDGE:-vmbr0}"
IMAGE="${RACK_DISPLAY_IMAGE:-/var/lib/vz/template/iso/debian-12-genericcloud-amd64.qcow2}"
CIUSER="${RACK_DISPLAY_USER:-rack}"
KEY="/root/.ssh/rack_display_ed25519"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "run as root on the Proxmox host" >&2
  exit 1
fi
[[ -f "$IMAGE" ]] || { echo "missing cloud image $IMAGE" >&2; exit 1; }

if [[ ! -f "$KEY" ]]; then
  ssh-keygen -t ed25519 -N '' -C rack-display -f "$KEY" >/dev/null
fi

if qm status "$VMID" &>/dev/null; then
  echo "VM $VMID already exists"
  qm config "$VMID"
  exit 0
fi

qm create "$VMID" \
  --name "$NAME" \
  --memory "$MEM_MB" \
  --cores "$CORES" \
  --cpu host \
  --net0 "virtio,bridge=${BRIDGE}" \
  --scsihw virtio-scsi-single \
  --ostype l26 \
  --agent enabled=1 \
  --serial0 socket \
  --vga std \
  --onboot 1 \
  --description "10-inch rack display. USB-A to HDMI passthrough is added after the cable is plugged in."

qm importdisk "$VMID" "$IMAGE" "$STORAGE"
qm set "$VMID" --scsi0 "${STORAGE}:vm-${VMID}-disk-0,discard=on,ssd=1"
qm resize "$VMID" scsi0 "${DISK_GB}G"
qm set "$VMID" --ide2 "${STORAGE}:cloudinit"
qm set "$VMID" --boot order=scsi0
qm set "$VMID" --ciuser "$CIUSER"
qm set "$VMID" --sshkeys "${KEY}.pub"
qm set "$VMID" --ipconfig0 ip=dhcp
qm set "$VMID" --nameserver 1.1.1.1
qm cloudinit update "$VMID"
qm start "$VMID"

echo "VM $VMID $NAME started"
echo "SSH key: $KEY"
