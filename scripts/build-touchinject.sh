#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Build the i386 guest input components:
#   guest/build/touchinject                  - uinput daemon (executable)
#   guest/build/libwebos_touchshim.so        - LD_PRELOAD shim for hidd
#
# No SDK needed: raw syscalls, static executable, and a freestanding shared
# object, both produced by clang + lld targeting i386 Linux.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$ROOT/guest/build"

LLD="${LLD:-/opt/homebrew/bin/ld.lld}"
if [ ! -x "$LLD" ]; then
  if command -v ld.lld >/dev/null 2>&1; then LLD="$(command -v ld.lld)"; else
    echo "error: ld.lld not found (brew install lld)" >&2
    exit 1
  fi
fi

# -mno-sse: these are freestanding programs whose entry stack is only 4-byte
# aligned; the compiler otherwise emits aligned SSE stores (movaps) that fault
# with a general protection error at startup.
CFLAGS="-target i386-linux-gnu -O2 -fno-builtin -nostdlib -fPIC -mno-sse -mno-sse2 -mno-mmx -mstackrealign"

clang $CFLAGS -static -fuse-ld="$LLD" \
      -o "$ROOT/guest/build/touchinject" "$ROOT/guest/touchinject.c"

clang $CFLAGS -shared -fuse-ld="$LLD" \
      -Wl,-soname,libwebos_touchshim.so \
      -o "$ROOT/guest/build/libwebos_touchshim.so" "$ROOT/guest/touchshim.c"

file "$ROOT/guest/build/touchinject" "$ROOT/guest/build/libwebos_touchshim.so"
/opt/homebrew/opt/llvm/bin/llvm-readelf --dyn-syms \
      "$ROOT/guest/build/libwebos_touchshim.so" | grep -E " open| ioctl| close" || true
