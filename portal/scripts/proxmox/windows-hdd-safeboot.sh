#!/usr/bin/env bash
# Put bare-metal Windows on /dev/sda4 into Safe Mode for next boot
# (fixes hanging "may take a while" circle after clone to new hardware).
# Run on Proxmox while booted from the internal OS — not from the Windows HDD.
set -euo pipefail

EFI="${EFI:-/dev/sda2}"
GUID_FIX="${GUID_FIX:-/usr/local/sbin/fix-windows-usb-bcd-guids.py}"

command -v python3 >/dev/null
command -v hivexregedit >/dev/null || true

MNT=$(mktemp -d /tmp/winefi-safe.XXXXXX)
cleanup() { umount "$MNT" 2>/dev/null || true; rmdir "$MNT" 2>/dev/null || true; }
trap cleanup EXIT

mount "$EFI" "$MNT"
BCD="$MNT/EFI/Microsoft/Boot/BCD"
test -f "$BCD"

python3 - <<'PY'
import hivex, struct
from pathlib import Path

bcd = Path("/tmp/PLACEHOLDER")
PY

# Prefer hivex: set SafeBoot element 25000080 = 0 (Minimal) on default loader
python3 - <<PY
import hivex, struct, shutil
from pathlib import Path

bcd_path = "$BCD"
shutil.copy2(bcd_path, bcd_path + ".pre-safeboot")
h = hivex.Hivex(bcd_path, write=True)
root = h.root()
objs = None
for n in h.node_children(root):
    if h.node_name(n) == "Objects":
        objs = n
        break

# Find Boot Manager {9dea862c-...} default (23000003) -> loader GUID
default_loader = None
for obj in h.node_children(objs):
    if h.node_name(obj).lower() != "{9dea862c-5cdd-4e70-acc1-f32b344d4795}":
        continue
    for c in h.node_children(obj):
        if h.node_name(c) != "Elements":
            continue
        for el in h.node_children(c):
            if h.node_name(el) != "23000003":
                continue
            for v in h.node_values(el):
                typ, raw = h.value_value(v)
                if typ == 1:
                    default_loader = raw.decode("utf-16le").rstrip("\x00")
print("default_loader", default_loader)

# Also find type 0x10200003 Windows loader with description Windows 11
loaders = []
for obj in h.node_children(objs):
    oid = h.node_name(obj)
    dtype = None
    desc = None
    elems = None
    for c in h.node_children(obj):
        nm = h.node_name(c)
        if nm == "Description":
            for v in h.node_values(c):
                if h.value_key(v) == "Type":
                    typ, raw = h.value_value(v)
                    dtype = struct.unpack("<I", raw)[0] if len(raw) >= 4 else None
        if nm == "Elements":
            elems = c
    if dtype == 0x10200003 and elems:
        for el in h.node_children(elems):
            if h.node_name(el) == "12000004":
                for v in h.node_values(el):
                    typ, raw = h.value_value(v)
                    if typ == 1:
                        desc = raw.decode("utf-16le").rstrip("\x00")
        loaders.append((oid, desc, elems))

target = None
if default_loader:
    for oid, desc, elems in loaders:
        if oid.lower() == default_loader.lower():
            target = (oid, elems)
            break
if target is None and loaders:
    target = (loaders[0][0], loaders[0][2])
if target is None:
    raise SystemExit("no Windows loader found in BCD")

oid, elems = target
print("setting SafeBoot on", oid)

# Element 25000080 SafeBoot: 0=Minimal, 1=Network, 2=DsRepair
safe_el = None
for el in h.node_children(elems):
    if h.node_name(el) == "25000080":
        safe_el = el
        break
val = struct.pack("<Q", 0)  # Minimal
if safe_el is None:
    safe_el = h.node_add_child(elems, "25000080")
h.node_set_value(safe_el, {"key": "Element", "t": 3, "value": struct.pack("<I", 0)})
# Also set 26000022 (bootstatuspolicy display) optional — skip
h.commit(bcd_path)
print("Safe Mode (Minimal) enabled for next Windows boot")
PY

rm -f "$MNT/EFI/Microsoft/Boot/BCD.LOG"
: >"$MNT/EFI/Microsoft/Boot/BCD.LOG1"
: >"$MNT/EFI/Microsoft/Boot/BCD.LOG2"
sync
echo "Done. Reboot and choose Windows 11 HDD — it should enter Safe Mode."
echo "After it works: boot Proxmox and run windows-hdd-clear-safeboot.sh (or remove element 25000080)."
