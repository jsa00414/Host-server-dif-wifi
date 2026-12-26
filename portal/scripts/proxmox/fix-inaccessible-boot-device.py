#!/usr/bin/env python3
"""Fix INACCESSIBLE_BOOT_DEVICE (0x7B) for Windows on AMD AHCI (1022:43eb)."""
from __future__ import annotations

import shutil
import struct
import subprocess
import tempfile
from pathlib import Path

import hivex

WIN = "/dev/sda4"
# AMD 500-series SATA on this host
TARGET_CDDB = [
    # Exact controller on this Gigabyte B550 machine
    ("pci#ven_1022&dev_43eb&cc_0106", "storahci"),
    ("pci#ven_1022&dev_43eb&cc_0106", "storahci"),  # dup ok
    # Common AMD AHCI
    ("pci#ven_1022&dev_7801&cc_0106", "storahci"),
    ("pci#ven_1022&dev_7901&cc_0106", "storahci"),
    ("pci#ven_1022&dev_43b6&cc_0106", "storahci"),
    ("pci#ven_1022&dev_43b7&cc_0106", "storahci"),
    ("pci#ven_1022&dev_43d0&cc_0106", "storahci"),
    ("pci#ven_1022&dev_43d1&cc_0106", "storahci"),
    # Intel AHCI fallbacks
    ("pci#ven_8086&dev_2922&cc_0106", "storahci"),
    ("pci#ven_8086&dev_3a22&cc_0106", "storahci"),
    ("pci#ven_8086&dev_1c02&cc_0106", "storahci"),
    ("pci#ven_8086&dev_1e02&cc_0106", "storahci"),
    ("pci#ven_8086&dev_8c02&cc_0106", "storahci"),
    ("pci#ven_8086&dev_9c03&cc_0106", "storahci"),
    ("pci#ven_8086&dev_a102&cc_0106", "storahci"),
    ("pci#ven_8086&dev_a182&cc_0106", "storahci"),
    ("pci#ven_8086&dev_a202&cc_0106", "storahci"),
    ("pci#ven_8086&dev_a282&cc_0106", "storahci"),
    ("pci#ven_8086&dev_a352&cc_0106", "storahci"),
    ("pci#ven_8086&dev_a382&cc_0106", "storahci"),
    # Generic class match style used by some hives
    ("pci#ven_1022&cc_0106", "storahci"),
    ("pci#ven_8086&cc_0106", "storahci"),
]


def get_values(h, node):
    out = {}
    for v in h.node_values(node):
        t, r = h.value_value(v)
        out[h.value_key(v)] = (t, r)
    return out


def ensure_child(h, parent, name):
    for c in h.node_children(parent):
        if h.node_name(c) == name:
            return c
    return h.node_add_child(parent, name)


def set_dword(h, node, key, value):
    h.node_set_value(node, {"key": key, "t": 4, "value": struct.pack("<I", value)})


def set_sz(h, node, key, value):
    h.node_set_value(
        node, {"key": key, "t": 1, "value": (value + "\x00").encode("utf-16le")}
    )


def set_expand_sz(h, node, key, value):
    # type 2 = REG_EXPAND_SZ
    h.node_set_value(
        node, {"key": key, "t": 2, "value": (value + "\x00").encode("utf-16le")}
    )


def main():
    subprocess.check_call(["ntfsfix", "-d", WIN])
    mnt = Path(tempfile.mkdtemp(prefix="win-"))
    try:
        try:
            subprocess.check_call(["mount", "-t", "ntfs3", "-o", "rw", WIN, str(mnt)])
        except subprocess.CalledProcessError:
            subprocess.check_call(["mount", "-t", "ntfs-3g", "-o", "rw", WIN, str(mnt)])

        stor = mnt / "Windows/System32/drivers/storahci.sys"
        print("storahci.sys exists:", stor.exists(), "size", stor.stat().st_size if stor.exists() else 0)
        if not stor.exists():
            raise SystemExit("missing storahci.sys — cannot fix 0x7B offline")

        hive = mnt / "Windows/System32/config/SYSTEM"
        shutil.copy2(hive, str(hive) + ".pre-0x7b-fix")
        h = hivex.Hivex(str(hive), write=True)
        root = h.root()
        select = [n for n in h.node_children(root) if h.node_name(n) == "Select"][0]
        current = struct.unpack("<I", get_values(h, select)["Current"][1][:4])[0]
        cset_name = f"ControlSet{current:03d}"
        cset = [n for n in h.node_children(root) if h.node_name(n) == cset_name][0]
        print("hive", cset_name)

        services = [n for n in h.node_children(cset) if h.node_name(n) == "Services"][0]
        control = [n for n in h.node_children(cset) if h.node_name(n) == "Control"][0]

        # Boot-critical storage stack
        for svc_name, start in (
            ("storahci", 0),
            ("stornvme", 0),
            ("disk", 0),
            ("partmgr", 0),
            ("volmgr", 0),
            ("volmgrx", 0),
            ("mountmgr", 0),
            ("ntfs", 0),
            ("fileinfo", 0),
            ("msisadrv", 0),
            ("pci", 0),
            ("acpi", 0),
            ("atapi", 0),
            ("storflt", 0),
            ("spaceport", 0),
        ):
            node = None
            for c in h.node_children(services):
                if h.node_name(c).lower() == svc_name.lower():
                    node = c
                    break
            if node is None:
                print("missing service", svc_name)
                continue
            set_dword(h, node, "Start", start)
            if svc_name.lower() == "storahci":
                set_expand_sz(h, node, "ImagePath", "system32\\drivers\\storahci.sys")
                set_sz(h, node, "Group", "SCSI Miniport")
                set_dword(h, node, "Type", 1)
                set_dword(h, node, "ErrorControl", 3)
                # Tag often 25-65; leave existing if present
            print(f"Start[{svc_name}]={start}")

        # Disable OEM RAID miniports that steal the device
        for c in h.node_children(services):
            name = h.node_name(c)
            low = name.lower()
            if any(
                x in low
                for x in (
                    "iastor",
                    "intelrst",
                    "optane",
                    "rstmw",
                    "lsi_sas",
                    "megasa",
                    "megasas",
                    "vmd",
                )
            ):
                set_dword(h, c, "Start", 4)
                print("disabled", name)

        # CriticalDeviceDatabase entries for AMD AHCI
        cddb = ensure_child(h, control, "CriticalDeviceDatabase")
        class_guid = "{4d36e97b-e325-11ce-bfc1-08002be10318}"  # SCSIAdapter
        seen = set()
        for key, svc in TARGET_CDDB:
            if key in seen:
                continue
            seen.add(key)
            node = ensure_child(h, cddb, key)
            set_sz(h, node, "Service", svc)
            set_sz(h, node, "ClassGUID", class_guid)
            print("CDDB", key, "->", svc)

        # Also under Control\Class SCSIAdapter, ensure LowerFilters don't block
        class_root = None
        for n in h.node_children(control):
            if h.node_name(n) == "Class":
                class_root = n
                break
        if class_root:
            for c in h.node_children(class_root):
                if h.node_name(c).lower() == "{4d36e97b-e325-11ce-bfc1-08002be10318}":
                    # clear filters
                    h.node_set_value(
                        c,
                        {
                            "key": "UpperFilters",
                            "t": 7,
                            "value": "\x00\x00".encode("utf-16le"),
                        },
                    )
                    h.node_set_value(
                        c,
                        {
                            "key": "LowerFilters",
                            "t": 7,
                            "value": "\x00\x00".encode("utf-16le"),
                        },
                    )
                    print("cleared SCSIAdapter filters")

        # PnP: ensure Start for PlugPlay
        for c in h.node_children(services):
            if h.node_name(c).lower() == "plugplay":
                set_dword(h, c, "Start", 2)

        h.commit(str(hive))
        print("SYSTEM hive updated for AMD AHCI 1022:43eb")

        # Write a marker
        (mnt / "Windows/0x7b-fix.txt").write_text(
            "storahci boot-start + CDDB for 1022:43eb\n", encoding="utf-8"
        )
        subprocess.check_call(["sync"])
    finally:
        subprocess.call(["umount", str(mnt)])
        mnt.rmdir()
    print("DONE_0x7B")


if __name__ == "__main__":
    main()
