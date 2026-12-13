#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Headless check of the New Device window with a stand-in downloader: consent,
# progress, cancel, failure and delete, drawn to PNG files (never shown, never a
# screen capture) and checked for clipping, larger text and Auto Layout warnings.
#   tests/setup_window.sh [OUTPUT_DIR]   (PNG files stay in OUTPUT_DIR; default is removed)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d /tmp/webos-setup-window.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
OUT="${1:-$WORK/images}"
SRC="$ROOT/app/Sources"
# From configs/ only what scripts/build-app.sh bundles: display ROMs built in this
# working copy are not part of an app.
mkdir -p "$WORK/runtime/configs"
cp -R "$ROOT/webos" "$ROOT/scripts" "$WORK/runtime/"
cp "$ROOT/configs/versions.json" "$WORK/runtime/configs/"
swiftc -swift-version 5 -target arm64-apple-macosx13.0 -package-name webos -parse-as-library \
  -framework Cocoa -framework ImageIO -framework UniformTypeIdentifiers \
  "$SRC"/Core/*.swift "$SRC"/WebOS/*.swift "$SRC/App/SetupController.swift" "$SRC/App/ErrorAlert.swift" "$ROOT/tests/setup_window.swift" \
  -o "$WORK/setup-window"
"$WORK/setup-window" "$WORK/runtime" "$OUT"
