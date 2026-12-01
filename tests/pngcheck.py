#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Tiny dependency-free PNG reader/differ used by tests/gestures.sh.

Usage:
  pngcheck.py diff A.png B.png [threshold]   # prints differing pixel ratio
  pngcheck.py info A.png                     # prints width height mean rgb
"""
import struct
import sys
import zlib


def read_png(path):
    d = open(path, "rb").read()
    if d[:8] != b"\x89PNG\r\n\x1a\n":
        raise SystemExit(f"{path}: not a PNG")
    i = 8
    idat = b""
    w = h = bd = ct = inter = None
    while i < len(d):
        ln = struct.unpack(">I", d[i:i + 4])[0]
        typ = d[i + 4:i + 8]
        body = d[i + 8:i + 8 + ln]
        i += 12 + ln
        if typ == b"IHDR":
            w, h, bd, ct, _comp, _filt, inter = struct.unpack(">IIBBBBB", body)
        elif typ == b"IDAT":
            idat += body
        elif typ == b"IEND":
            break
    if bd != 8 or ct != 2 or inter != 0:
        raise SystemExit(f"{path}: expected 8-bit RGB non-interlaced (got bd={bd} ct={ct})")
    raw = zlib.decompress(idat)
    stride = w * 3
    out = bytearray()
    prev = bytearray(stride)
    p = 0
    for _y in range(h):
        f = raw[p]
        p += 1
        line = bytearray(raw[p:p + stride])
        p += stride
        if f == 1:
            for x in range(3, stride):
                line[x] = (line[x] + line[x - 3]) & 255
        elif f == 2:
            for x in range(stride):
                line[x] = (line[x] + prev[x]) & 255
        elif f == 3:
            for x in range(stride):
                a = line[x - 3] if x >= 3 else 0
                line[x] = (line[x] + ((a + prev[x]) >> 1)) & 255
        elif f == 4:
            for x in range(stride):
                a = line[x - 3] if x >= 3 else 0
                b = prev[x]
                c = prev[x - 3] if x >= 3 else 0
                pp = a + b - c
                pa, pb, pc = abs(pp - a), abs(pp - b), abs(pp - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[x] = (line[x] + pr) & 255
        out += line
        prev = line
    return w, h, bytes(out)


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    mode = sys.argv[1]
    if mode == "info":
        w, h, pix = read_png(sys.argv[2])
        n = w * h
        r = sum(pix[0::3]) / n
        g = sum(pix[1::3]) / n
        b = sum(pix[2::3]) / n
        print(f"{w}x{h} mean={r:.1f},{g:.1f},{b:.1f}")
        return
    if mode == "diff":
        a = read_png(sys.argv[2])
        b = read_png(sys.argv[3])
        thresh = int(sys.argv[4]) if len(sys.argv) > 4 else 16
        if a[0] != b[0] or a[1] != b[1]:
            print("1.0000 (size mismatch)")
            return
        pa, pb = a[2], b[2]
        step = 7 * 3  # sample every 7th pixel
        diff = 0
        total = 0
        for i in range(0, len(pa) - 2, step):
            if (abs(pa[i] - pb[i]) > thresh or
                    abs(pa[i + 1] - pb[i + 1]) > thresh or
                    abs(pa[i + 2] - pb[i + 2]) > thresh):
                diff += 1
            total += 1
        print(f"{diff / total:.4f}")
        return
    raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
