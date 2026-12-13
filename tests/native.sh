#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/webos-native-tests.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
SRC="$ROOT/app/Sources"
swiftc -swift-version 5 -target arm64-apple-macosx13.0 -package-name webos -framework Cocoa \
  "$SRC"/Core/*.swift "$SRC/WebOS/Touch.swift" "$SRC/WebOS/GuestShell.swift" \
  "$SRC/WebOS/PackageServer.swift" "$SRC/App/DisplayView.swift" "$ROOT/tests/native_regressions.swift" \
  -o "$TEST_DIR/native-regressions"
python3 "$ROOT/tests/native_regressions.py" "$TEST_DIR/native-regressions"
swiftc -swift-version 5 -target arm64-apple-macosx13.0 -framework Cocoa -parse-as-library \
  "$ROOT/app/Sources/App/QuitWhenIdle.swift" "$ROOT/tests/quit_when_idle.swift" \
  -o "$TEST_DIR/quit-when-idle"
"$TEST_DIR/quit-when-idle"
swiftc -swift-version 5 -target arm64-apple-macosx13.0 -package-name webos -framework Cocoa -parse-as-library \
  "$ROOT/app/Sources/App/AdvancedSection.swift" "$ROOT/app/Sources/Core/Welcome.swift" "$ROOT/app/Sources/App/Console.swift" "$ROOT/app/Sources/App/EditMenu.swift" \
  "$ROOT/app/Sources/App/ErrorAlert.swift" "$ROOT/app/Sources/App/TourOverlay.swift" "$ROOT/app/Sources/App/TourStops.swift" "$ROOT/tests/interface.swift" \
  -o "$TEST_DIR/interface"
"$TEST_DIR/interface"
