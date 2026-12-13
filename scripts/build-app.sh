#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Build the native macOS frontend.  No Xcode project is required: swiftc with
# the command line tools is enough.  Produces:
#   app/build/WebOS Emulator.app
#   app/build/WebOSEmulator            (raw binary, for --self-test)
#
# Optional environment:
#   WEBOS_TOOLS  prefix made by scripts/tools/build.sh; the app then carries those
#                tools in Contents/Resources/Tools and their licence texts in
#                Contents/Resources/Licences
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/app/Sources"
OUT="$ROOT/app/build"
BIN="$OUT/WebOSEmulator"
APP="$OUT/WebOS Emulator.app"

mkdir -p "$OUT"
# One module here; Package.swift builds the same folders as separate modules.
swiftc -O -swift-version 5 -target arm64-apple-macosx13.0 -package-name webos \
  -framework Cocoa -framework ImageIO -framework UniformTypeIdentifiers \
  "$SRC"/Core/*.swift "$SRC"/WebOS/*.swift "$SRC"/App/*.swift -o "$BIN"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/WebOSEmulator"
# Runtime resources are exclusively project code and project-owned guest helpers.
# Proprietary images, generated vendor patches/ROMs and development state stay out.
RUNTIME="$APP/Contents/Resources/Runtime"
mkdir -p "$RUNTIME/configs" "$RUNTIME/scripts" "$RUNTIME/guest/build"
cp "$ROOT/webos" "$RUNTIME/webos"
cp "$ROOT/configs/versions.json" "$RUNTIME/configs/versions.json"
for SCRIPT in guest_image.py image_download.py patch-vgabios.py build-vgabios.sh make-devshell-image.sh build-touchinject.sh patch-touchpanel.py overlay-guard.py; do
  cp "$ROOT/scripts/$SCRIPT" "$RUNTIME/scripts/"
done
cp "$ROOT/guest/touchinject.c" "$ROOT/guest/touchshim.c" "$RUNTIME/guest/"
if [ ! -f "$ROOT/guest/build/touchinject" ] || [ ! -f "$ROOT/guest/build/libwebos_touchshim.so" ]; then
  "$ROOT/scripts/build-touchinject.sh"  # needs lld
fi
cp "$ROOT/guest/build/touchinject" "$ROOT/guest/build/libwebos_touchshim.so" "$RUNTIME/guest/build/"
cp "$ROOT/LICENSE" "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/"
ICON_WORK="$(mktemp -d)"
trap 'rm -rf "$ICON_WORK"' EXIT
swift "$ROOT/scripts/build-app-icon.swift" "$ROOT/app/Resources/AppIcon.png" "$ICON_WORK/ClassicWebOS.iconset"
iconutil -c icns "$ICON_WORK/ClassicWebOS.iconset" -o "$APP/Contents/Resources/ClassicWebOS.icns"
find "$RUNTIME" -name '__pycache__' -prune -exec rm -rf {} +
if [ -n "${WEBOS_TOOLS:-}" ]; then
  /usr/bin/python3 -I -B "$ROOT/scripts/tools/bundle.py" "$WEBOS_TOOLS" \
    "$APP/Contents/Resources/Tools" "$APP/Contents/Resources/Licences"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Classic webOS</string>
  <key>CFBundleDisplayName</key><string>Classic webOS</string>
  <key>CFBundleIdentifier</key><string>io.github.heartu2.webosonmac</string>
  <key>CFBundleExecutable</key><string>WebOSEmulator</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>ClassicWebOS</string>
  <key>CFBundleShortVersionString</key><string>0.2.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>NSHumanReadableCopyright</key><string>Copyright © 2026 HEARTU2. GPL-3.0-only.</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"

# ad-hoc signature so the bundle launches without a developer certificate
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "built $APP"
echo "raw:  $BIN"
echo "test: scripts/build-selftest.sh, then app/build/selftest/webos-selftest --self-test 2.2.4"
