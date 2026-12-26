#!/usr/bin/env python3
"""Rewrite Windows BCD partition/disk GUIDs onto a cloned USB stick.

Reads GPT unique GUIDs for the stick's EFI + Windows partitions and disk,
finds the old partition/disk GUIDs currently referenced by BCD device
elements, and replaces them in-place with hivex.

Usage (EFI volume already mounted):
  fix-windows-usb-bcd-guids.py --bcd /mnt/efi/EFI/Microsoft/Boot/BCD \\
      --disk-guid ... --efi-guid ... --win-guid ...
"""
from __future__ import annotations

import argparse
import shutil
import sys
import uuid
from pathlib import Path

import hivex

# Device-element type field at offset 0x10 == 6 → GPT partition device.
PARTITION_DEVICE_TYPE = 6


def _as_uuid(text: str) -> uuid.UUID:
    return uuid.UUID(text.strip().strip("{}"))


def _extract_partition_device_guids(blob: bytes) -> tuple[uuid.UUID, uuid.UUID] | None:
    """Return (part_guid, disk_guid) for a type-6 partition device blob."""
    if len(blob) < 72:
        return None
    # Layout (common): 16 zero | type:u32=6 | pad:u32 | size:u32=0x48 | pad:u32
    #                  | part_guid:16 | pad:8 | disk_guid:16 | ...
    typ = int.from_bytes(blob[0x10:0x14], "little")
    if typ != PARTITION_DEVICE_TYPE:
        return None
    part = uuid.UUID(bytes_le=blob[0x20:0x30])
    disk = uuid.UUID(bytes_le=blob[0x38:0x48])
    return part, disk


def discover_old_guids(h: hivex.Hivex) -> tuple[set[uuid.UUID], set[uuid.UUID]]:
    """Collect partition + disk GUIDs currently referenced by BCD devices."""
    parts: set[uuid.UUID] = set()
    disks: set[uuid.UUID] = set()

    def walk(node: int) -> None:
        for v in h.node_values(node):
            typ, raw = h.value_value(v)
            if not isinstance(raw, (bytes, bytearray)) or len(raw) < 72:
                continue
            parsed = _extract_partition_device_guids(bytes(raw))
            if not parsed:
                # Nested locate devices embed a type-6 blob later in the buffer.
                idx = bytes(raw).find(b"\x06\x00\x00\x00\x00\x00\x00\x00\x48\x00\x00\x00")
                if idx >= 0 and idx + 0x38 <= len(raw):
                    # idx points at type dword; part at idx+0x10, disk at idx+0x28
                    part = uuid.UUID(bytes_le=bytes(raw)[idx + 0x10 : idx + 0x20])
                    disk = uuid.UUID(bytes_le=bytes(raw)[idx + 0x28 : idx + 0x38])
                    parts.add(part)
                    disks.add(disk)
                continue
            part, disk = parsed
            parts.add(part)
            disks.add(disk)
        for child in h.node_children(node):
            walk(child)

    walk(h.root())
    return parts, disks


def rewrite_blob(
    blob: bytes,
    replacements: list[tuple[bytes, bytes, str]],
) -> tuple[bytes, list[str]]:
    hits: list[str] = []
    out = bytearray(blob)
    for old, new, label in replacements:
        start = 0
        while True:
            idx = out.find(old, start)
            if idx < 0:
                break
            out[idx : idx + 16] = new
            hits.append(f"{label}@{idx}")
            start = idx + 16
    return bytes(out), hits


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--bcd", required=True, type=Path, help="Path to EFI BCD hive")
    ap.add_argument("--disk-guid", required=True, help="USB GPT disk GUID")
    ap.add_argument("--efi-guid", required=True, help="USB EFI partition unique GUID")
    ap.add_argument("--win-guid", required=True, help="USB Windows partition unique GUID")
    ap.add_argument(
        "--backup",
        type=Path,
        default=None,
        help="Backup path (default: <bcd>.pre-usb-fix)",
    )
    args = ap.parse_args(argv)

    bcd: Path = args.bcd
    if not bcd.is_file():
        print(f"missing BCD: {bcd}", file=sys.stderr)
        return 1

    new_disk = _as_uuid(args.disk_guid)
    new_efi = _as_uuid(args.efi_guid)
    new_win = _as_uuid(args.win_guid)

    backup = args.backup or bcd.with_suffix(bcd.suffix + ".pre-usb-fix")
    shutil.copy2(bcd, backup)
    print(f"backup -> {backup}")

    h_ro = hivex.Hivex(str(bcd), write=False)
    old_parts, old_disks = discover_old_guids(h_ro)
    print(f"discovered partition GUIDs: {sorted(map(str, old_parts))}")
    print(f"discovered disk GUIDs: {sorted(map(str, old_disks))}")

    replacements: list[tuple[bytes, bytes, str]] = []
    for old in old_disks:
        if old != new_disk:
            replacements.append((old.bytes_le, new_disk.bytes_le, f"disk:{old}"))
    # Heuristic: EFI entries are the ones also used by Boot Manager path
    # \EFI\Microsoft\Boot\bootmgfw.efi — still replace every non-matching
    # partition GUID. Prefer mapping: if only 2 distinct old parts, the one
    # that appears with bootmgfw device tends to be EFI. Safer: replace any
    # old part that equals neither new GUID — but we need EFI vs Windows map.
    # Use size of unique set: when 2 parts present, map by counting references
    # is fragile. Instead require caller OR use: whichever old part GUID is
    # NOT the Windows volume's "osdevice" majority → EFI.
    # Practical approach used here: replace EVERY old partition GUID that is
    # not already new_win/new_efi. If exactly 2 old parts, assign:
    #   the part that appears in the {9dea862c...} Boot Manager device → EFI
    #   the other → Windows.

    efi_old: uuid.UUID | None = None
    win_old: uuid.UUID | None = None
    root = h_ro.root()
    objs = None
    for n in h_ro.node_children(root):
        if h_ro.node_name(n) == "Objects":
            objs = n
            break
    if objs is not None:
        for obj in h_ro.node_children(objs):
            if h_ro.node_name(obj).lower() != "{9dea862c-5cdd-4e70-acc1-f32b344d4795}":
                continue
            for c in h_ro.node_children(obj):
                if h_ro.node_name(c) != "Elements":
                    continue
                for el in h_ro.node_children(c):
                    if h_ro.node_name(el) != "11000001":
                        continue
                    for v in h_ro.node_values(el):
                        typ, raw = h_ro.value_value(v)
                        parsed = _extract_partition_device_guids(bytes(raw))
                        if parsed:
                            efi_old = parsed[0]
    for p in old_parts:
        if p in (new_efi, new_win):
            continue
        if efi_old is not None and p == efi_old:
            replacements.append((p.bytes_le, new_efi.bytes_le, f"efi-part:{p}"))
        else:
            # Remaining non-EFI partition GUIDs → Windows volume
            replacements.append((p.bytes_le, new_win.bytes_le, f"win-part:{p}"))
            win_old = p

    if not replacements:
        print("nothing to rewrite (BCD already matches USB GUIDs)")
        return 0

    print("replacements:")
    for old, new, label in replacements:
        print(f"  {label} -> {uuid.UUID(bytes_le=new)}")

    h = hivex.Hivex(str(bcd), write=True)
    total = 0

    def walk(node: int, path: str) -> None:
        nonlocal total
        for v in h.node_values(node):
            key = h.value_key(v)
            typ, raw = h.value_value(v)
            if not isinstance(raw, (bytes, bytearray)) or len(raw) < 16:
                continue
            new_raw, hits = rewrite_blob(bytes(raw), replacements)
            if not hits:
                continue
            h.node_set_value(node, {"key": key, "t": typ, "value": new_raw})
            total += len(hits)
            print(f"  fixed {path}\\{key or '(default)'} :: {', '.join(hits)}")
        for child in h.node_children(node):
            walk(child, f"{path}\\{h.node_name(child)}")

    walk(h.root(), "")
    h.commit(str(bcd))
    print(f"committed {total} GUID replacement(s)")

    # Drop transaction logs so firmware does not replay pre-edit state.
    for name in ("BCD.LOG", "BCD.LOG1", "BCD.LOG2"):
        log = bcd.parent / name
        if log.exists():
            if name == "BCD.LOG":
                log.unlink()
            else:
                log.write_bytes(b"")
    print(f"efi_old={efi_old} win_old={win_old}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
