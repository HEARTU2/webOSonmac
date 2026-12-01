#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Fail-closed, version-pinned patches for separately acquired SDK plugins.

Only generated compatibility copies may be passed here; never vendor archives.
Hashes were independently extracted from each version's pristine SDK disk.
"""
import hashlib
import pathlib
import sys

SHA256 = {
    "1.4.5": "85943d35d33b705bacb1315e88bf4012aab8e1cffd288396251c59236660d7bd",
    "2.2.4": "d66946364517c399527b4319a4bf5111acee44a8d5c9e753fc811bccd184e6f6",
    "3.0.5": "b0cc903e69efefce195a5c6d052ffcccfce7ff6d4cd3fc5341a3ef6f6c3d0846",
}


def patch(data, version):
    expected = SHA256.get(version)
    if not expected or hashlib.sha256(data).hexdigest() != expected:
        raise ValueError(f"unsupported or modified {version} touchpanel plugin; SHA-256 mismatch")
    old = b"/dev/input/event3\0" if version == "1.4.5" else b"/dev/input/keypad0\0"
    if data.count(old) != 1:
        raise ValueError("expected exactly one original touchpanel device path")
    out = bytearray(data.replace(old, b"/dev/touchpanel".ljust(len(old), b"\0")))
    # Preserve 1.x's existing BTN_LEFT routing; these offsets belong only to 2/3.x.
    patches = [] if version == "1.4.5" else [
        (0x1144, bytes.fromhex("6683f81d"), bytes.fromhex("663d1001")),
        (0x1168, bytes.fromhex("8b83a4820000"), bytes.fromhex("8b83a0820000")),
        (0x0EC1, bytes.fromhex("3d83030000"), bytes.fromhex("3d00000000")),
    ]
    for off, before, after in patches:
        if len(before) != len(after) or out[off:off + len(before)] != before:
            raise ValueError(f"unexpected touchpanel instruction bytes at 0x{off:x}")
        out[off:off + len(before)] = after
    return bytes(out)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: patch-touchpanel.py <generated-plugin-copy> <version>")
    target = pathlib.Path(sys.argv[1])
    try:
        result = patch(target.read_bytes(), sys.argv[2])
    except ValueError as error:
        raise SystemExit(str(error))
    target.write_bytes(result)
    print(f"patched verified {sys.argv[2]} touchpanel compatibility copy")
