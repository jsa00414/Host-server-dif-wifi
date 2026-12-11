#!/usr/bin/env python3
"""Offline repair for Windows cloned onto new bare-metal hardware."""
from __future__ import annotations

import os
import shutil
import struct
import subprocess
import tempfile
from pathlib import Path

import hivex

EFI = Path(os.environ.get("EFI_DEV", "/dev/sda2"))
WIN = Path(os.environ.get("WIN_DEV", "/dev/sda4"))


def run(cmd: list[str]) -> None:
    print("+", " ".join(cmd))
    subprocess.check_call(cmd)


def mount(dev: str, mnt: Path, fs: str | None = None) -> None:
    mnt.mkdir(parents=True, exist_ok=True)
    cmd = ["mount"]
    if fs:
        cmd += ["-t", fs]
    if fs == "ntfs3" or (fs is None and "sda4" in dev):
        cmd = ["mount", "-t", "ntfs3", "-o", "rw,remove_hiberfile"]
        try:
            subprocess.check_call(cmd + [dev, str(mnt)])
            return
        except subprocess.CalledProcessError:
            cmd = ["mount", "-t", "ntfs-3g", "-o", "rw,remove_hiberfile"]
    cmd += [dev, str(mnt)]
    subprocess.check_call(cmd)


def get_values(h: hivex.Hivex, node: int) -> dict:
    out = {}
    for v in h.node_values(node):
        typ, raw = h.value_value(v)
        out[h.value_key(v)] = (typ, raw)
    return out


def ensure_child(h: hivex.Hivex, parent: int, name: str) -> int:
    for c in h.node_children(parent):
        if h.node_name(c) == name:
            return c
    return h.node_add_child(parent, name)


def set_dword(h: hivex.Hivex, node: int, key: str, value: int) -> None:
    h.node_set_value(node, {"key": key, "t": 4, "value": struct.pack("<I", value)})


def set_sz(h: hivex.Hivex, node: int, key: str, value: str) -> None:
    h.node_set_value(
        node, {"key": key, "t": 1, "value": (value + "\x00").encode("utf-16le")}
    )


def delete_tree(h: hivex.Hivex, node: int) -> None:
    for c in list(h.node_children(node)):
        delete_tree(h, c)
        h.node_delete_child(c)


def repair_bcd(efi_mnt: Path) -> None:
    bcd_path = efi_mnt / "EFI/Microsoft/Boot/BCD"
    shutil.copy2(bcd_path, str(bcd_path) + ".pre-repair")
    h = hivex.Hivex(str(bcd_path), write=True)
    root = h.root()
    objs = [n for n in h.node_children(root) if h.node_name(n) == "Objects"][0]

    default = None
    for obj in h.node_children(objs):
        if h.node_name(obj).lower() != "{9dea862c-5cdd-4e70-acc1-f32b344d4795}":
            continue
        for c in h.node_children(obj):
            if h.node_name(c) != "Elements":
                continue
            for el in h.node_children(c):
                if h.node_name(el) == "23000003":
                    vals = get_values(h, el)
                    if "Element" in vals and vals["Element"][0] == 1:
                        default = vals["Element"][1].decode("utf-16le").rstrip("\x00")

    target_elems = None
    target_oid = None
    for obj in h.node_children(objs):
        oid = h.node_name(obj)
        dtype = None
        elems = None
        for c in h.node_children(obj):
            if h.node_name(c) == "Description":
                vals = get_values(h, c)
                if "Type" in vals:
                    dtype = struct.unpack("<I", vals["Type"][1][:4])[0]
            if h.node_name(c) == "Elements":
                elems = c
        if dtype == 0x10200003:
            if default and oid.lower() == default.lower():
                target_elems, target_oid = elems, oid
            elif target_elems is None:
                target_elems, target_oid = elems, oid

    assert target_elems and target_oid
    print("BCD loader", target_oid)

    def set_int_el(code: str, value: int, remove: bool = False) -> None:
        el = None
        for child in h.node_children(target_elems):
            if h.node_name(child) == code:
                el = child
                break
        if remove:
            if el is not None:
                h.node_delete_child(el)
                print("removed", code)
            return
        if el is None:
            el = h.node_add_child(target_elems, code)
        # BCD integers are 8-byte little-endian blobs (hivex type 3 = binary)
        h.node_set_value(
            el, {"key": "Element", "t": 3, "value": struct.pack("<Q", value)}
        )
        print("set", code, "=", value)

    # Clear SafeBoot (didn't help / can confuse)
    set_int_el("25000080", 0, remove=True)
    # bootlog Yes (26000020? actually 16000048 is bool bootlog — 0x16000048)
    # sos Yes = 16000010
    # Boolean elements are 1-byte / 8-byte; use binary 01
    def set_bool_el(code: str, value: bool) -> None:
        el = None
        for child in h.node_children(target_elems):
            if h.node_name(child) == code:
                el = child
                break
        if el is None:
            el = h.node_add_child(target_elems, code)
        h.node_set_value(
            el,
            {
                "key": "Element",
                "t": 3,
                "value": struct.pack("<Q", 1 if value else 0),
            },
        )
        print("set bool", code, "=", value)

    set_bool_el("16000010", True)  # sos
    set_bool_el("16000048", True)  # bootlog
    # nointegritychecks can help unsigned drivers during migrate
    set_bool_el("16000048", True)
    # detecthal
    set_bool_el("16000015", True)

    h.commit(str(bcd_path))
    for name in ("BCD.LOG",):
        p = efi_mnt / "EFI/Microsoft/Boot" / name
        if p.exists():
            p.unlink()
    for name in ("BCD.LOG1", "BCD.LOG2"):
        p = efi_mnt / "EFI/Microsoft/Boot" / name
        p.write_bytes(b"")
    # refresh bootx64
    bootmgfw = efi_mnt / "EFI/Microsoft/Boot/bootmgfw.efi"
    bootx64 = efi_mnt / "EFI/Boot/bootx64.efi"
    if bootmgfw.exists():
        bootx64.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(bootmgfw, bootx64)
    print("BCD repaired")


def repair_system_hive(win_mnt: Path) -> None:
    hive = win_mnt / "Windows/System32/config/SYSTEM"
    assert hive.exists(), hive
    shutil.copy2(hive, str(hive) + ".pre-hw-repair")
    h = hivex.Hivex(str(hive), write=True)
    root = h.root()
    select = None
    for n in h.node_children(root):
        if h.node_name(n) == "Select":
            select = n
            break
    vals = get_values(h, select)
    current = struct.unpack("<I", vals["Current"][1][:4])[0]
    cset = f"ControlSet{current:03d}"
    print("Using", cset)
    cset_node = None
    for n in h.node_children(root):
        if h.node_name(n) == cset:
            cset_node = n
            break
    services = None
    control = None
    for n in h.node_children(cset_node):
        nm = h.node_name(n)
        if nm == "Services":
            services = n
        if nm == "Control":
            control = n

    # Force inbox AHCI/NVMe/disk stack to boot-start
    for svc, start in (
        ("storahci", 0),
        ("stornvme", 0),
        ("disk", 0),
        ("partmgr", 0),
        ("volmgr", 0),
        ("volmgrx", 0),
        ("mountmgr", 0),
        ("ntfs", 0),
        ("msisadrv", 0),
        ("pci", 0),
        ("acpi", 0),
        ("vmbus", 3),  # not needed bare metal
        ("EbdaAdapter", 4),
    ):
        node = None
        for c in h.node_children(services):
            if h.node_name(c).lower() == svc.lower():
                node = c
                break
        if node is None:
            continue
        set_dword(h, node, "Start", start)
        print(f"service {svc} Start={start}")

    # Disable common OEM storage filters that break on new hardware
    kill = (
        "iaStorAVC",
        "iaStorAC",
        "iaStorV",
        "IntelOptane",
        "Optane",
        "RstMwService",
        "dump_iaStor",
        "LSI_SAS",
        "uufs",
        "EhStorClass",
    )
    for c in h.node_children(services):
        name = h.node_name(c)
        if any(k.lower() in name.lower() for k in kill):
            set_dword(h, c, "Start", 4)
            print("disabled OEM service", name)

    # Strip UpperFilters/LowerFilters on disk/volume IDE classes
    class_root = None
    for n in h.node_children(control):
        if h.node_name(n) == "Class":
            class_root = n
            break
    interesting = {
        "{4d36e967-e325-11ce-bfc1-08002be10318}",  # DiskDrive
        "{4d36e965-e325-11ce-bfc1-08002be10318}",  # CDROM
        "{71a27cdd-812a-11d0-bec7-08002be2092f}",  # Volume
        "{4d36e96a-e325-11ce-bfc1-08002be10318}",  # HDC
        "{4d36e97b-e325-11ce-bfc1-08002be10318}",  # SCSIAdapter
    }
    if class_root:
        for c in h.node_children(class_root):
            name = h.node_name(c)
            if name.lower() not in interesting and name not in interesting:
                # compare case-insensitive
                if name.lower() not in {x.lower() for x in interesting}:
                    continue
            vals = get_values(h, c)
            for filt in ("UpperFilters", "LowerFilters"):
                if filt in vals:
                    # clear multi_sz
                    h.node_set_value(
                        c, {"key": filt, "t": 7, "value": "\x00\x00".encode("utf-16le")}
                    )
                    print("cleared", name, filt)

    # Force device re-enumeration: delete Enum\PCI and Enum\SCSI (keep USB/ACPI roots)
    enum = None
    for n in h.node_children(cset_node):
        if h.node_name(n) == "Enum":
            enum = n
            break
    if enum:
        for child_name in ("PCI", "SCSI", "IDE", "SWD", "DISPLAY"):
            for c in list(h.node_children(enum)):
                if h.node_name(c).upper() == child_name:
                    print("deleting Enum\\" + child_name)
                    delete_tree(h, c)
                    h.node_delete_child(c)

    # Disable Fast Startup / hibernation path
    session = None
    power = None
    for n in h.node_children(control):
        if h.node_name(n) == "Session Manager":
            session = n
        if h.node_name(n) == "Power":
            power = n
    if power:
        set_dword(h, power, "HibernateEnabled", 0)
        print("HibernateEnabled=0")
    if session:
        # clear pending renames if present
        vals = get_values(h, session)
        if "PendingFileRenameOperations" in vals:
            h.node_set_value(
                session,
                {
                    "key": "PendingFileRenameOperations",
                    "t": 7,
                    "value": "\x00\x00".encode("utf-16le"),
                },
            )
            print("cleared PendingFileRenameOperations")

    # Graphics: ensure basicdisplay/basicrender can start
    for svc, start in (("BasicDisplay", 3), ("BasicRender", 3), ("vga", 3)):
        for c in h.node_children(services):
            if h.node_name(c).lower() == svc.lower():
                set_dword(h, c, "Start", start)
                print(f"service {svc} Start={start}")

    h.commit(str(hive))
    print("SYSTEM hive repaired")


def main() -> None:
    run(["ntfsfix", "-d", str(WIN)])
    efi_mnt = Path(tempfile.mkdtemp(prefix="efi-"))
    win_mnt = Path(tempfile.mkdtemp(prefix="win-"))
    try:
        mount(str(EFI), efi_mnt)
        mount(str(WIN), win_mnt, fs="ntfs3")
        repair_bcd(efi_mnt)
        repair_system_hive(win_mnt)
        # drop pagefile/hiber leftovers that can confuse first boot
        for rel in ("hiberfil.sys", "pagefile.sys", "swapfile.sys"):
            p = win_mnt / rel
            if p.exists():
                try:
                    p.unlink()
                    print("removed", rel)
                except OSError as e:
                    print("skip remove", rel, e)
        subprocess.check_call(["sync"])
    finally:
        subprocess.call(["umount", str(efi_mnt)])
        subprocess.call(["umount", str(win_mnt)])
        efi_mnt.rmdir()
        win_mnt.rmdir()
    print("REPAIR_DONE")


if __name__ == "__main__":
    main()
