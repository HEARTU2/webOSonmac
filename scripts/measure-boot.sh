#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Measure cold-boot time to the first Luna frame, N times, on a throwaway copy.
#
# Usage: scripts/measure-boot.sh [version] [runs]
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VER="${1:-2.2.4}"
RUNS="${2:-3}"
TAG="${VER//./}"
BASE="images/work/webos${TAG}-base.qcow2"
ISO_DIR="images/work/extract-${TAG}"
ROM="configs/vgabios/vgabios-stdvga-webos-480x800.bin"
ISO=$(ls "$ISO_DIR"/*disk002.iso 2>/dev/null | head -1)
OUT="logs/boot-times-${TAG}.txt"
mkdir -p logs
: > "$OUT"

for run in $(seq 1 "$RUNS"); do
  IMG="$(mktemp -d)/boot.qcow2"
  cp "$BASE" "$IMG"
  SOCK="/tmp/webosboot-$$-$run.sock"
  rm -f "$SOCK"
  START=$(python3 -c 'import time;print(time.time())')
  qemu-system-i386 -no-user-config -M pc -cpu qemu32 -m 512 -smp 1 \
    -drive "file=$IMG,if=ide,format=qcow2,index=0" \
    -drive "file=$ISO,media=cdrom,format=raw,index=2" \
    -boot order=dc -vga std -global "VGA.romfile=$ROM" \
    -display none -qmp "unix:$SOCK,server,nowait" -monitor none \
    -netdev user,id=n0,restrict=on -device e1000,netdev=n0 > "logs/boot-$run.log" 2>&1 &
  QPID=$!
  t_luna=""
  for i in $(seq 1 90); do
    sleep 2
    python3 scripts/qmp.py "$SOCK" '{"execute":"screendump","arguments":{"filename":"/tmp/probe.ppm"}}' >/dev/null 2>&1 || continue
    n=$(python3 - <<'PY'
import os
try:
    d=open('/tmp/probe.ppm','rb').read(); p=d.split(b'\n',3)
    w,h=map(int,p[1].split())
    nb=sum(1 for b in p[3] if b)
    print(nb if (w==480 and h==800 and nb>300000) else 0)
except Exception:
    print(0)
PY
)
    if [ "$n" != "0" ]; then
      t_luna=$(python3 -c "import time;print(f'{time.time()-$START:.1f}')")
      break
    fi
  done
  kill "$QPID" 2>/dev/null
  wait "$QPID" 2>/dev/null
  rm -f "$SOCK"
  echo "run $run: first Luna frame after ${t_luna:-TIMEOUT}s" | tee -a "$OUT"
done
