#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Install or uninstall the native frontend for the current user.
# Only project-owned files are touched: the app bundle and its UserDefaults.
# OS images, snapshots and user data are never removed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Classic webOS.app"
BUILT="$ROOT/app/build/WebOS Emulator.app"
DEST_DIR="${WEBOS_INSTALL_DIR:-$HOME/Applications}"
DEST="$DEST_DIR/$APP_NAME"
BUNDLE_ID="io.github.heartu2.webosonmac"

usage() {
    cat <<EOF
usage: scripts/install-app.sh [--uninstall]

  (default)     build if needed, then install to ~/Applications/Classic webOS.app
  --uninstall   remove that app bundle and its preferences; keep OS images and data
EOF
}

case "${1:-}" in
    --uninstall)
        if [ -d "$DEST" ]; then
            EXISTING_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist" 2>/dev/null || true)
            if [ "$EXISTING_ID" != "$BUNDLE_ID" ]; then echo "refusing to remove unrelated app: $DEST" >&2; exit 1; fi
            rm -rf "$DEST"
            echo "removed $DEST"
        else
            echo "not installed at $DEST"
        fi
        defaults delete "$BUNDLE_ID" 2>/dev/null || true
        echo "kept: project images, overlays, snapshots and evidence"
        exit 0
        ;;
    "" ) ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 2 ;;
esac

"$ROOT/scripts/build-app.sh"

mkdir -p "$DEST_DIR"
if [ -e "$DEST" ]; then
    EXISTING_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist" 2>/dev/null || true)
    if [ "$EXISTING_ID" != "$BUNDLE_ID" ]; then
        echo "refusing to replace an unrelated application: $DEST" >&2
        exit 1
    fi
fi
STAGED="$(mktemp -d "$DEST_DIR/.classic-webos-install.XXXXXX")"
trap 'rm -rf "$STAGED"' EXIT
cp -R "$BUILT" "$STAGED/$APP_NAME"
codesign --verify --deep --strict "$STAGED/$APP_NAME"
# Retain a recovery copy of the old project-owned app after successful replacement.
PREVIOUS="$DEST_DIR/.Classic webOS Previous-$(date +%Y%m%dT%H%M%S)-$$.app"
if [ -e "$DEST" ]; then mv "$DEST" "$PREVIOUS"; fi
if ! mv "$STAGED/$APP_NAME" "$DEST"; then
    [ ! -e "$PREVIOUS" ] || mv "$PREVIOUS" "$DEST"
    exit 1
fi
[ ! -e "$PREVIOUS" ] || echo "previous app retained: $PREVIOUS"
echo "installed: $DEST"
echo "launch:    open \"$DEST\""
echo "uninstall: scripts/install-app.sh --uninstall"
echo
echo "Runtime resources are bundled; user data lives in ~/Library/Application Support/Classic webOS."
echo "Open New Device for dependency detection, SDK archive import/download and device creation."
