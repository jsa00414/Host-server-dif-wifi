#!/bin/bash
# Hide Proxmox VM 103 (win11-hdmi / 192.168.8.188) from guest software
# that checks hypervisor CPUID, QEMU SMBIOS, Proxmox MAC OUI, or the guest agent.
# Pattern matches VM 102's hide settings; SMBIOS mirrors the Lenovo
# ThinkCentre M720q host so it lines up with the passed-through iGPU.
#
# After this script, run hide-vm103-guest.ps1 elevated inside Windows once
# to disable guest Hyper-V/VBS (otherwise HypervisorPresent stays True and
# vEthernet Default Switch remains). Keep IP 192.168.8.188 via static config
# or a DHCP reservation for MAC 00:1B:21:12:B4:33.
set -euo pipefail

VMID="${VMID:-103}"

SMBIOS1='uuid=a7f2c91e-4b8d-4e6a-9c31-8f0e5d2a1b77,base64=1,manufacturer=TEVOT1ZP,product=MTBUNzAwMkNVUw==,version=VGhpbmtDZW50cmUgTTcyMHE=,serial=TUowOUFBTUstSERNSQ==,sku=TEVOT1ZPX01UXzEwVDdfQlVfVGhpbmtfRk1fVGhpbmtDZW50cmUgTTcyMHE=,family=VGhpbmtDZW50cmUgTTcyMHE='

ARGS='-vnc 0.0.0.0:3,password=on -smbios type=0,vendor=LENOVO,version=M1UKT79A,date=03/12/2026 -smbios type=2,manufacturer=LENOVO,product=312D,version=SDK0J40697,serial=MJ09AAMK-HDMI -smbios type=3,manufacturer=LENOVO,version=Defaultstring,serial=MJ09AAMK-HDMI,asset=NoAssetTag,sku=Defaultstring -global kvm-apic.vapic=false'

# Intel OUI instead of Proxmox BC:24:11
NET0='e1000e=00:1B:21:12:B4:33,bridge=vmbr0,firewall=0'

echo "Applying hide-VM settings to ${VMID}..."
qm set "$VMID" -cpu 'host,hidden=1,flags=+pcid'
qm set "$VMID" -smbios1 "$SMBIOS1"
qm set "$VMID" -args "$ARGS"
qm set "$VMID" -agent enabled=0
qm set "$VMID" -net0 "$NET0"

echo "Config:"
qm config "$VMID" | grep -E 'cpu:|smbios|args:|agent:|net0:|name:'

if [[ "${REBOOT:-1}" == "1" ]]; then
  echo "Restarting VM ${VMID} so CPU/SMBIOS/MAC hide takes effect..."
  qm shutdown "$VMID" --timeout 60 || qm stop "$VMID"
  sleep 3
  qm start "$VMID"
fi

echo "Done. If DHCP moves the guest off .188, set a static IP or reservation for 00:1B:21:12:B4:33."
echo "Then run hide-vm103-guest.ps1 elevated in Windows and reboot."
