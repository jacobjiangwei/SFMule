#!/usr/bin/env python3
"""Write a Finder .DS_Store for a mounted HFS+ DMG volume without GUI/AppleScript."""

from __future__ import annotations

import argparse
import ctypes
import os
import plistlib
import struct
import sys
import time
from pathlib import Path

MAC_EPOCH_OFFSET = 2082844800  # seconds between 1904-01-01 and 1970-01-01


def to_hfs_local_time(unix_seconds: int) -> int:
    """Convert Unix UTC timestamp to HFS+ local-time seconds since 1904-01-01."""
    gmtoff = time.localtime(unix_seconds).tm_gmtoff
    return (unix_seconds + gmtoff + MAC_EPOCH_OFFSET) & 0xFFFFFFFF


def volume_creation_mac_time(mount_point: Path) -> int:
    """Return HFS+ volume creation timestamp (local seconds since 1904-01-01)."""
    try:
        libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib")

        class AttrList(ctypes.Structure):
            _fields_ = [
                ("bitmapcount", ctypes.c_uint16),
                ("reserved", ctypes.c_uint16),
                ("commonattr", ctypes.c_uint32),
                ("volattr", ctypes.c_uint32),
                ("dirattr", ctypes.c_uint32),
                ("fileattr", ctypes.c_uint32),
                ("forkattr", ctypes.c_uint32),
            ]

        class Timespec(ctypes.Structure):
            _fields_ = [("tv_sec", ctypes.c_long), ("tv_nsec", ctypes.c_long)]

        class VolCreateBuf(ctypes.Structure):
            _fields_ = [("length", ctypes.c_uint32), ("crtime", Timespec)]

        # ATTR_BIT_MAP_COUNT = 5, ATTR_CMN_CRTIME = 0x00000200, ATTR_VOL_INFO = 0x80000000
        alist = AttrList(5, 0, 0x00000200, 0x80000000, 0, 0, 0)
        buf = VolCreateBuf()
        rc = libc.getattrlist(
            os.fsencode(str(mount_point)),
            ctypes.byref(alist),
            ctypes.byref(buf),
            ctypes.sizeof(buf),
            0,
        )
        if rc == 0 and buf.crtime.tv_sec > 0:
            return to_hfs_local_time(int(buf.crtime.tv_sec))
    except Exception:
        pass
    st = os.stat(mount_point)
    birth = getattr(st, "st_birthtime", st.st_ctime)
    return to_hfs_local_time(int(birth))


def build_alias_v2(mount_point: Path, volume_name: str, rel_bg_path: str) -> bytes:
    """Build a classic macOS Alias v2 record pointing to rel_bg_path inside volume_name."""
    rel_parts = rel_bg_path.strip("/").split("/")
    target = mount_point.joinpath(*rel_parts)
    parent = target.parent

    target_st = os.stat(target)
    parent_st = os.stat(parent)
    vol_mac_date = volume_creation_mac_time(mount_point)
    file_mac_date = to_hfs_local_time(int(getattr(target_st, "st_birthtime", target_st.st_ctime)))

    vol_bytes = volume_name.encode("mac_roman", errors="replace")[:27]
    file_name = target.name
    file_bytes = file_name.encode("mac_roman", errors="replace")[:63]
    parent_name = parent.name
    carbon_path = ":".join([volume_name, *rel_parts]).encode("mac_roman", errors="replace")
    posix_path = ("/" + "/".join(rel_parts)).encode("utf-8")
    mount_path = f"/Volumes/{volume_name}".encode("utf-8")

    def tag_entry(tag: int, payload: bytes) -> bytes:
        pad = b"\x00" if (len(payload) & 1) else b""
        return struct.pack(">hH", tag, len(payload)) + payload + pad

    def unicode_payload(text: str) -> bytes:
        utf16 = text.encode("utf-16-be")
        return struct.pack(">H", len(utf16) // 2) + utf16

    tags = b"".join([
        tag_entry(0, parent_name.encode("mac_roman", errors="replace")),
        tag_entry(2, carbon_path),
        tag_entry(14, unicode_payload(file_name)),
        tag_entry(15, unicode_payload(volume_name)),
        tag_entry(18, posix_path),
        tag_entry(19, mount_path),
        struct.pack(">hH", -1, 0),
    ])

    rec_size = 150 + len(tags)
    header = struct.pack(
        ">4sHHH28sI2sHI64sII4s4shhIH10s",
        b"\x00\x00\x00\x00",                    # appinfo
        rec_size,                                # recsize
        2,                                       # version 2
        0,                                       # kind: file
        bytes([len(vol_bytes)]) + vol_bytes.ljust(27, b"\x00"),
        vol_mac_date & 0xFFFFFFFF,
        b"H+",                                   # HFS+
        5,                                       # ejectable / disk image
        parent_st.st_ino & 0xFFFFFFFF,           # parent CNID
        bytes([len(file_bytes)]) + file_bytes.ljust(63, b"\x00"),
        target_st.st_ino & 0xFFFFFFFF,           # target CNID
        file_mac_date & 0xFFFFFFFF,
        b"\x00\x00\x00\x00",                     # creator
        b"\x00\x00\x00\x00",                     # type
        -1,                                      # nlvl_from
        -1,                                      # nlvl_to
        0x00000D02,                              # volume attributes
        0,                                       # volfsid
        b"\x00" * 10,                            # reserved
    )
    assert len(header) == 150
    return header + tags


def encode_record(filename: str, code: bytes, dtype: bytes, value: bytes) -> bytes:
    name_utf16 = filename.encode("utf-16-be")
    header = struct.pack(">I", len(name_utf16) // 2) + name_utf16 + code + dtype
    if dtype == b"blob":
        return header + struct.pack(">I", len(value)) + value
    if dtype == b"type":
        assert len(value) == 4
        return header + value
    raise ValueError(f"Unsupported DS_Store record type: {dtype!r}")


def write_ds_store(output_path: Path, records: list[tuple[str, bytes, bytes, bytes]]) -> None:
    """Serialize a valid Buddy-Allocator + B-tree .DS_Store file."""
    records = sorted(records, key=lambda r: (r[0].lower(), r[1]))

    leaf_payload = struct.pack(">II", 0, len(records)) + b"".join(
        encode_record(name, code, dtype, val) for name, code, dtype, val in records
    )
    if len(leaf_payload) > 0x1000:
        raise ValueError(f"Leaf node overflow ({len(leaf_payload)} > 4096 bytes)")

    # Buddy-allocator layout in a 16384-byte (2^14) space (offset 0 = file offset 4):
    #   [0x0000, 0x0020)  32 B  Bud1 header (reserved)
    #   [0x0020, 0x0040)  32 B  Block 1: DSDB superblock (log2=5)
    #   [0x0040, 0x0800)        Free blocks: 2^6, 2^7, 2^8, 2^9, 2^10
    #   [0x0800, 0x1000) 2048 B Block 0: Bookkeeping root (log2=11)
    #   [0x1000, 0x2000) 4096 B Block 2: B-tree leaf node (log2=12)
    #   [0x2000, 0x4000) 8192 B Free block: 2^13
    space = bytearray(0x4000)

    # Header at offset 0x0000
    root_offset = 0x0800
    root_size = 0x0800
    space[0:32] = struct.pack(">4sIII16s", b"Bud1", root_offset, root_size, root_offset, b"\x00" * 16)

    # Block 1: DSDB superblock at 0x0020
    dsdb = struct.pack(">IIIII12s", 2, 0, len(records), 1, 0x1000, b"\x00" * 12)
    space[0x0020:0x0040] = dsdb

    # Block 0: Bookkeeping root at 0x0800
    offsets = [0x0800 | 11, 0x0020 | 5, 0x1000 | 12] + [0] * (256 - 3)
    free_map = {
        6: [0x0040],
        7: [0x0080],
        8: [0x0100],
        9: [0x0200],
        10: [0x0400],
        13: [0x2000],
    }
    bookkeeping = bytearray()
    bookkeeping += struct.pack(">II", 3, 0)
    bookkeeping += struct.pack(">256I", *offsets)
    bookkeeping += struct.pack(">IB4sI", 1, 4, b"DSDB", 1)
    for power in range(32):
        items = free_map.get(power, [])
        bookkeeping += struct.pack(">I", len(items))
        for addr in items:
            bookkeeping += struct.pack(">I", addr)
    assert len(bookkeeping) <= root_size
    space[root_offset : root_offset + len(bookkeeping)] = bookkeeping

    # Block 2: B-tree leaf node at 0x1000
    space[0x1000 : 0x1000 + len(leaf_payload)] = leaf_payload

    output_path.write_bytes(struct.pack(">I", 1) + bytes(space))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mount", required=True, type=Path)
    parser.add_argument("--volume-name", default="SFMule")
    parser.add_argument("--background", default=".background/background.tiff")
    parser.add_argument("--width", type=int, default=660)
    parser.add_argument("--height", type=int, default=400)
    parser.add_argument("--titlebar-height", type=int, default=28)
    parser.add_argument("--icon-size", type=float, default=128.0)
    parser.add_argument("--app-name", default="SFMule.app")
    parser.add_argument("--app-x", type=int, default=180)
    parser.add_argument("--app-y", type=int, default=196)
    parser.add_argument("--applications-x", type=int, default=480)
    parser.add_argument("--applications-y", type=int, default=196)
    args = parser.parse_args()

    alias_bytes = build_alias_v2(args.mount, args.volume_name, args.background)

    bwsp = plistlib.dumps(
        {
            "ContainerShowSidebar": False,
            "ShowPathbar": False,
            "ShowSidebar": False,
            "ShowStatusBar": False,
            "ShowTabView": False,
            "ShowToolbar": False,
            "WindowBounds": f"{{{{220, 180}}, {{{args.width}, {args.height + args.titlebar_height}}}}}",
        },
        fmt=plistlib.FMT_BINARY,
    )

    icvp = plistlib.dumps(
        {
            "arrangeBy": "none",
            "backgroundColorBlue": 0.918,
            "backgroundColorGreen": 0.945,
            "backgroundColorRed": 0.969,
            "backgroundImageAlias": alias_bytes,
            "backgroundType": 2,
            "gridOffsetX": 0.0,
            "gridOffsetY": 0.0,
            "gridSpacing": 100.0,
            "iconSize": float(args.icon_size),
            "labelOnBottom": True,
            "showIconPreview": True,
            "showItemInfo": False,
            "textSize": 13.0,
            "viewOptionsVersion": 1,
        },
        fmt=plistlib.FMT_BINARY,
    )

    def iloc(x: int, y: int) -> bytes:
        return struct.pack(">II6s2s", x, y, b"\xff\xff\xff\xff\xff\xff", b"\x00\x00")

    records = [
        (".", b"bwsp", b"blob", bwsp),
        (".", b"icvp", b"blob", icvp),
        (".", b"vstl", b"type", b"icnv"),
        ("Applications", b"Iloc", b"blob", iloc(args.applications_x, args.applications_y)),
        (args.app_name, b"Iloc", b"blob", iloc(args.app_x, args.app_y)),
    ]
    write_ds_store(args.mount / ".DS_Store", records)
    return 0


if __name__ == "__main__":
    sys.exit(main())
