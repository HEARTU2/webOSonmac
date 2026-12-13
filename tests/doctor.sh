#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Doctor: boot a version headlessly, capture evidence, and report what the
# guest actually did.  Never modifies the working image (uses a throwaway copy).
#
# Usage: tests/doctor.sh [version] [--keep]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VER="${1:-2.2.4}"
KEEP="${2:-}"
log="evidence/doctor-$VER-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$log"

echo "== doctor: webOS $VER =="
echo "evidence dir: $log"

TMPIMG="$(mktemp -d)/doctor.qcow2"
cp "images/work/webos${VER//./}.qcow2" "$TMPIMG" 2>/dev/null \
  || cp "images/work/webos224-base.qcow2" "$TMPIMG"
echo "image: $TMPIMG"

BOOT_ISO=$(python3 - "$VER" <<'PY'
import json,sys,os
c=json.load(open("configs/versions.json"))["versions"][sys.argv[1]]
tag=sys.argv[1].replace(".","")
print(os.path.join("images/work",f"extract-{tag}",c["boot_iso"]))
PY
)
ROM=$(python3 -c "import json;print(json.load(open('configs/versions.json'))['versions']['$VER']['qemu']['vga_rom'])")

qmp="$log/qmp.sock"
qemu-system-i386 -no-user-config -M pc -cpu qemu32 -m 512 -smp 1 \
  -drive "file=$TMPIMG,if=ide,format=qcow2,index=0" \
  -drive "file=$BOOT_ISO,media=cdrom,format=raw,index=2" \
  -boot order=dc -vga std -global "VGA.romfile=$ROM" \
  -display none -qmp "unix:$qmp,server,nowait" -monitor none \
  -netdev user,id=n0,restrict=on,hostfwd=tcp:127.0.0.1:15522-:22 -device e1000,netdev=n0 \
  > "$log/qemu.log" 2>&1 &
QPID=$!

echo "waiting 150 s for boot ..."
sleep 150

if ! kill -0 "$QPID" 2>/dev/null; then
  echo "FAIL: qemu exited early (see $log/qemu.log)"
else
  python3 scripts/qmp_screendump.py "$qmp" "$log/screen.ppm" >/dev/null 2>&1
  if [ -f "$log/screen.ppm" ]; then
    python3 - "$log/screen.ppm" "$log/screen.png" <<'PY'
import struct, sys, zlib
src, dst = sys.argv[1], sys.argv[2]
d = open(src,'rb').read(); p = d.split(b'\n',3); w,h = map(int, p[1].split()); pix = p[3]
raw = b''.join(b'\x00'+pix[y*w*3:(y+1)*w*3] for y in range(h))
def ch(t,b):
    c=t+b; return struct.pack('>I',len(b))+c+struct.pack('>I',zlib.crc32(c)&0xffffffff)
open(dst,'wb').write(b'\x89PNG\r\n\x1a\n'+ch(b'IHDR',struct.pack('>IIBBBBB',w,h,8,2,0,0,0))+ch(b'IDAT',zlib.compress(raw,9))+ch(b'IEND',b''))
print(f"screen: {w}x{h} -> {dst}")
PY
    nonblack=$(python3 - "$log/screen.ppm" <<'PY'
import sys
d=open(sys.argv[1],'rb').read(); p=d.split(b'\n',3)
print(sum(1 for b in p[3] if b))
PY
)
    echo "non-black bytes: $nonblack"
  else
    echo "WARN: no screendump"
  fi
  if nc -z -G 2 127.0.0.1 15522 2>/dev/null; then
    echo "guest userspace: ssh port open (userspace reached)"
  else
    echo "guest userspace: ssh port closed (not reached or dropbear down)"
  fi
  kill "$QPID" 2>/dev/null
fi
sleep 2
echo "done. evidence in $log"
