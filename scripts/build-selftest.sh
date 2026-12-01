#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Build the self-test program from the app's device code. It needs the runtime
# resources of a built app beside it, so build the app first.
#   app/build/selftest/webos-selftest
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/app/Sources"
OUT="$ROOT/app/build/selftest"
RUNTIME="$ROOT/app/build/WebOS Emulator.app/Contents/Resources/Runtime"
[ -d "$RUNTIME" ] || { echo "ERROR: build the app first: scripts/build-app.sh" >&2; exit 1; }
rm -rf "$OUT"
mkdir -p "$OUT"
cp -R "$RUNTIME" "$OUT/Runtime"
swiftc -O -swift-version 5 -target arm64-apple-macosx13.0 -package-name webos \
  -framework Cocoa -framework ImageIO -framework UniformTypeIdentifiers \
  "$SRC"/Core/*.swift "$SRC"/WebOS/*.swift "$ROOT"/tests/SelfTest/*.swift -o "$OUT/webos-selftest"
echo "built $OUT/webos-selftest"
