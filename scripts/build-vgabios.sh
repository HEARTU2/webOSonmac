#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Generate the patched SeaVGABIOS ROMs for every configured webOS geometry.
# Mode 0x160 is the VBE mode the SDK kernels request (vga=864); the guest image
# itself is never modified. See scripts/patch-vgabios.py for the explanation.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# Locate QEMU's shipped SeaVGABIOS stdvga ROM.
SRC="${QEMU_VGABIOS:-}"
if [ -z "$SRC" ]; then
  # Prefer the selected QEMU installation, including symlinked package prefixes.
  # This supports a private tool bundle without relying on global Homebrew paths.
  SRC="$(python3 - <<'PY'
from pathlib import Path
import shutil
executable = shutil.which("qemu-system-i386")
if executable:
    paths = [Path(executable), Path(executable).resolve()]
    for path in paths:
        candidate = path.parent.parent / "share/qemu/vgabios-stdvga.bin"
        if candidate.is_file():
            print(candidate)
            break
PY
)"
fi
if [ -z "$SRC" ] && [ -n "${WEBOS_BUNDLED_TOOLS:-}" ]; then
  # An app that carries its tools never borrows installed firmware.
  SRC="$WEBOS_BUNDLED_TOOLS/share/qemu/vgabios-stdvga.bin"
  if [ ! -f "$SRC" ]; then
    echo "error: Reinstall the app: share/qemu/vgabios-stdvga.bin is missing from it." >&2
    exit 1
  fi
fi
if [ -z "$SRC" ]; then
  for cand in \
    /opt/homebrew/share/qemu/vgabios-stdvga.bin \
    /usr/local/share/qemu/vgabios-stdvga.bin \
    /usr/share/qemu/vgabios-stdvga.bin; do
    [ -f "$cand" ] && SRC="$cand" && break
  done
fi
if [ -z "$SRC" ] || [ ! -f "$SRC" ]; then
  echo "error: QEMU firmware vgabios-stdvga.bin is missing. In the app, open Dependencies and choose its firmware folder; CLI users may set QEMU_VGABIOS." >&2
  exit 1
fi

mkdir -p "$ROOT/configs/vgabios"
for spec in "1.4.5:320:480" "2.2.4:480:800" "3.0.5:1024:768"; do
  IFS=: read -r VER W H <<<"$spec"
  OUT="$ROOT/configs/vgabios/vgabios-stdvga-webos-${W}x${H}.bin"
  if [ -f "$OUT" ] && [ "$OUT" -nt "$SRC" ] && [ "$OUT" -nt "$ROOT/scripts/patch-vgabios.py" ]; then
    echo "up to date: $OUT"
    continue
  fi
  echo "source ROM: $SRC; webOS $VER -> ${W}x${H}"
  python3 "$ROOT/scripts/patch-vgabios.py" "$SRC" "$OUT" "$W" "$H"
done
