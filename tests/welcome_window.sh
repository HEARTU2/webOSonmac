#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Headless check of the welcome window, the guided path and the main window's tour,
# with a stand-in downloader and a made-up library in a temporary data root. No machine
# is started and nothing is put on the screen: windows are drawn to PNG files (never a
# screen capture) and checked for clipping, larger text, both appearances and Auto Layout
# warnings.
#   tests/welcome_window.sh [OUTPUT_DIR]   (PNG files stay in OUTPUT_DIR; default is removed)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d /tmp/webos-welcome-window.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
OUT="${1:-$WORK/images}"
SRC="$ROOT/app/Sources"
# The library installs its runtime from Runtime beside the program, as an app does.
# From configs/ only what scripts/build-app.sh bundles: display ROMs built in this
# working copy are not part of an app.
mkdir -p "$WORK/Runtime/configs"
cp -R "$ROOT/webos" "$ROOT/scripts" "$ROOT/guest" "$WORK/Runtime/"
cp "$ROOT/configs/versions.json" "$WORK/Runtime/configs/"
APP=()
while IFS= read -r file; do APP+=("$file"); done < <(find "$SRC/App" -name '*.swift' ! -name main.swift | sort)
swiftc -swift-version 5 -target arm64-apple-macosx13.0 -package-name webos -parse-as-library \
  -framework Cocoa -framework ImageIO -framework UniformTypeIdentifiers \
  "$SRC"/Core/*.swift "$SRC"/WebOS/*.swift "${APP[@]}" "$ROOT/tests/welcome_window.swift" \
  -o "$WORK/welcome-window"
"$WORK/welcome-window" "$OUT"
