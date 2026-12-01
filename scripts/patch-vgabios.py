#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Patch QEMU's SeaVGABIOS (Bochs VBE) ROM to expose a 480x800x32 VBE mode.

Why this exists
---------------
The webOS SDK emulator images are built for VirtualBox's VGA BIOS, whose first
"custom video mode" (``CustomVideoMode1=480x800x32``) is VBE mode 0x160.  The
webOS kernel is booted with ``vga=864`` (0x360), i.e. "VBE mode 0x160", and
`/etc/event.d/LunaSysMgr` only selects the "mantaray" (Pre-class phone) platform
when the framebuffer reports exactly 480x800:

    if [ `head -1 /sys/class/graphics/fb0/virtual_size` == "480,800" ]

QEMU's stdvga Bochs-VBE BIOS ships a fixed mode table that has no 480x800 mode,
so the kernel silently falls back to a text console, /dev/fb0 never appears and
Luna cannot start with the correct platform assets.

This script edits the *mode table inside the ROM image* (a documented, GPL
SeaVGABIOS data structure) so that an unused high mode (2560x1600x32) becomes
480x800x32 with mode number 0x160.  The guest OS is not modified at all.

Usage:
  patch-vgabios.py <qemu vgabios-stdvga.bin> <output.bin>
"""
import struct
import sys

ENTRY = 14  # sizeof(struct generic_svga_mode) in the shipped ROM build
MODE_SIG = bytes.fromhex("0001040080029001080810" "0000a0")


def parse(rom, base):
    out = []
    for k in range(0, 200):
        off = base + k * ENTRY
        if off + ENTRY > len(rom):
            break
        b = rom[off:off + ENTRY]
        mode = struct.unpack("<H", b[0:2])[0]
        mm = b[2]
        w, h = struct.unpack("<HH", b[4:8])
        d = b[8]
        ss = struct.unpack("<H", b[12:14])[0]
        out.append((off, mode, mm, w, h, d, ss))
        if mode == 0xFFFF:
            break
    return out


def main(src, dst, width=480, height=800, depth=32):
    rom = bytearray(open(src, "rb").read())
    base = rom.find(MODE_SIG)
    if base < 0:
        raise SystemExit("SeaVGABIOS mode table signature not found")
    modes = parse(rom, base)
    if not modes or modes[0][1] != 0x100:
        raise SystemExit("unexpected mode table layout")

    # Refuse to double-patch.
    if any(m[1] == 0x160 for m in modes):
        raise SystemExit("mode 0x160 already present")
    existing = next((m for m in modes if m[1] == 0x160), None)
    if existing is not None:
        raise SystemExit(f"mode 0x160 already present as {existing[3]}x{existing[4]}x{existing[5]}")

    # 0x18c is 2560x1600x32: a mode nothing in this emulator needs.
    target = next((m for m in modes if m[1] == 0x18C), None)
    if target is None:
        raise SystemExit("expected donor mode 0x18c not found")
    off, _, mm, _, _, _, ss = target

    entry = struct.pack("<HBBHHBBBBH", 0x160, mm, 0, width, height, depth, 8, 16, 0, ss)
    assert len(entry) == ENTRY, len(entry)
    rom[off:off + ENTRY] = entry

    # PCI option ROMs are checksum-validated by the firmware (SeaBIOS refuses to
    # execute a ROM whose bytes do not sum to 0 mod 256).  Fix the trailing
    # checksum byte after editing the mode table.
    rom[-1] = (-sum(rom[:-1])) & 0xFF
    assert sum(rom) % 256 == 0, "option ROM checksum fix failed"

    open(dst, "wb").write(rom)

    modes = parse(bytearray(rom), base)
    new = next(m for m in modes if m[1] == 0x160)
    print(f"patched table at 0x{base:x}: mode 0x18c -> "
          f"0x{new[1]:x} {new[3]}x{new[4]}x{new[5]} (entry at 0x{off:x})")
    print(f"wrote {dst} ({len(rom)} bytes)")


if __name__ == "__main__":
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    w = int(sys.argv[3]) if len(sys.argv) > 3 else 480
    h = int(sys.argv[4]) if len(sys.argv) > 4 else 800
    main(sys.argv[1], sys.argv[2], w, h)
