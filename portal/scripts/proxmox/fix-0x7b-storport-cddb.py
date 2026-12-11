#!/usr/bin/env python3
"""Hard fix for INACCESSIBLE_BOOT_DEVICE on AMD 1022:43eb (class 010601)."""
from __future__ import annotations

import shutil
import struct
import subprocess
import tempfile
from pathlib import Path

import hivex

WIN = "/dev/sda4"
SCSI_GUID = "{4d36e97b-e325-11ce-bfc1-08002be10318}"
PCI_BRIDGE_GUID = "{4d36e97d-e325-11ce-bfc1-08002be10318}"

CDDB_STORAHCI = [
    "pci#ven_1022&dev_43eb&subsys_0ae71028&rev_00",
    "pci#ven_1022&dev_43eb&subsys_0ae71028",
    "pci#ven_1022&dev_43eb&cc_010601",
    "pci#ven_1022&dev_43eb&cc_0106",
    "pci#ven_1022&dev_43eb",
    "pci#cc_010601",
    "acpi#cls_0001&subcls_0006&pi_01",
]

CDDB_PCI = [
    "pci#ven_1022&dev_1483&cc_060400",
    "pci#ven_1022&dev_1483&cc_0604",
    "pci#cc_060400",
    "pci#cc_0604",
]

DISABLE_SERVICES = {
    "amdsata",
    "amdxata",
    "amdsbs",
    "iastorac",
    "iastorafs",
    "iastorafsservice",
    "iastorav",
    "iastoravc",
    "iastorv",
    "rstmwservice",
    "3ware",
    "adp80xx",
    "arcsas",
    "chtsiscsi",
    "cht4iscsi",
    "hpsamd",
    "itsas35i",
    "megasr",
    "mpi3drvi",
    "mvumis",
    "nvstor",
    "percsas2i",
    "percsas3i",
    "pvscsi",
    "sisraid2",
    "sisraid4",
    "smartsamd",
    "stexstor",
    "vsmraid",
    "vstxraid",
    "lsi_sas",
    "lsi_sas2i",
    "lsi_sas3i",
    "megasas2i",
    "megasas35i",
    "applessd",
}


def set_dword(h, node, key, value):
    h.node_set_value(node, {"key": key, "t": 4, "value": struct.pack("<I", value)})


def set_sz(h, node, key, value):
    h.node_set_value(
        node, {"key": key, "t": 1, "value": (value + "\x00").encode("utf-16le")}
    )


def set_expand_sz(h, node, key, value):
    h.node_set_value(
        node, {"key": key, "t": 2, "value": (value + "\x00").encode("utf-16le")}
    )


def ensure_child(h, parent, name):
    for c in h.node_children(parent):
        if h.node_name(c) == name:
            return c
    return h.node_add_child(parent, name)


def delete_child_named(h, parent, name):
    for c in h.node_children(parent):
        if h.node_name(c).lower() == name.lower():
            h.node_delete_child(c)
            return True
    return False


def find_service(h, services, name):
    for c in h.node_children(services):
        if h.node_name(c).lower() == name.lower():
            return c
    return None


def main():
    subprocess.check_call(["ntfsfix", "-d", WIN])
    mnt = Path(tempfile.mkdtemp(prefix="win7b-"))
    try:
        try:
            subprocess.check_call(["mount", "-t", "ntfs3", "-o", "rw", WIN, str(mnt)])
        except subprocess.CalledProcessError:
            subprocess.check_call(["mount", "-t", "ntfs-3g", "-o", "rw", WIN, str(mnt)])

        hive = mnt / "Windows/System32/config/SYSTEM"
        shutil.copy2(hive, str(hive) + ".pre-0x7b-cddb601")
        h = hivex.Hivex(str(hive), write=True)
        root = h.root()
        cset = [n for n in h.node_children(root) if h.node_name(n) == "ControlSet001"][0]
        services = [n for n in h.node_children(cset) if h.node_name(n) == "Services"][0]
        control = [n for n in h.node_children(cset) if h.node_name(n) == "Control"][0]

        storport = find_service(h, services, "storport")
        if storport is None:
            storport = h.node_add_child(services, "storport")
            print("created Services\\storport")
        set_expand_sz(h, storport, "ImagePath", "system32\\drivers\\storport.sys")
        set_dword(h, storport, "Type", 1)
        set_dword(h, storport, "Start", 0)
        set_dword(h, storport, "ErrorControl", 3)
        set_sz(h, storport, "Group", "SCSI Miniport")
        set_dword(h, storport, "Tag", 20)

        storahci = find_service(h, services, "storahci")
        if storahci is None:
            raise SystemExit("storahci service missing")
        set_expand_sz(h, storahci, "ImagePath", "system32\\drivers\\storahci.sys")
        set_dword(h, storahci, "Type", 1)
        set_dword(h, storahci, "Start", 0)
        set_dword(h, storahci, "ErrorControl", 3)
        set_sz(h, storahci, "Group", "SCSI Miniport")
        set_dword(h, storahci, "Tag", 25)
        delete_child_named(h, storahci, "StartOverride")
        print("storahci Start=0 Tag=25")

        for name in (
            "disk",
            "partmgr",
            "volmgr",
            "volmgrx",
            "mountmgr",
            "ntfs",
            "pci",
            "acpi",
            "acpiex",
        ):
            node = find_service(h, services, name)
            if node:
                set_dword(h, node, "Start", 0)
                delete_child_named(h, node, "StartOverride")

        for c in list(h.node_children(services)):
            name = h.node_name(c)
            if name.lower() in DISABLE_SERVICES:
                set_dword(h, c, "Start", 4)
                delete_child_named(h, c, "StartOverride")
                print("disabled", name)

        cddb = ensure_child(h, control, "CriticalDeviceDatabase")
        for key in CDDB_STORAHCI:
            node = ensure_child(h, cddb, key)
            set_sz(h, node, "Service", "storahci")
            set_sz(h, node, "ClassGUID", SCSI_GUID)
            print("CDDB", key, "-> storahci")

        for key in CDDB_PCI:
            node = ensure_child(h, cddb, key)
            set_sz(h, node, "Service", "pci")
            set_sz(h, node, "ClassGUID", PCI_BRIDGE_GUID)
            print("CDDB", key, "-> pci")

        h.commit(str(hive))
        (mnt / "Windows/0x7b-fix-cddb601.txt").write_text(
            "storport + pci#cc_010601 + disabled amdsata\n", encoding="utf-8"
        )
        subprocess.check_call(["sync"])
        print("DONE")
    finally:
        subprocess.call(["umount", str(mnt)])
        try:
            mnt.rmdir()
        except OSError:
            pass


if __name__ == "__main__":
    main()
