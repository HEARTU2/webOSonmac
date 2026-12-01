#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Build a simple local DMG for the native frontend.  No notarization and no
# developer certificate are used; this is for local distribution/testing only.
#
# Optional environment:
#   WEBOS_SOURCE_TREE  directory of complete corresponding source to include
#   WEBOS_SOURCE_URL   where that source is published (defaults to the repo)
#   WEBOS_SOURCE_REV   tag or commit of that source
#   WEBOS_DMG_VERSION  version in the filename (defaults to 0.1.0)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${WEBOS_DMG_VERSION:-0.1.0}"
ARCH="arm64"
"$ROOT/scripts/build-app.sh" >/dev/null

STAGE="$(mktemp -d)"
WORK="$(mktemp -d)"
MOUNTED=""
cleanup() {
  # Never remove the work folder while the image is still mounted inside it.
  if [ -n "$MOUNTED" ] && ! hdiutil detach -quiet "$MOUNTED"; then
    echo "warning: still mounted at $MOUNTED" >&2
    rm -rf "$STAGE"
    return
  fi
  rm -rf "$STAGE" "$WORK"
}
trap cleanup EXIT
cp -R "$ROOT/app/build/WebOS Emulator.app" "$STAGE/Classic webOS.app"
codesign --verify --deep --strict "$STAGE/Classic webOS.app"
cp "$ROOT/LICENSE" "$STAGE/Licence.txt"
if [ -f "$ROOT/release/public/THIRD_PARTY_NOTICES.md" ]; then
  cp "$ROOT/release/public/THIRD_PARTY_NOTICES.md" "$STAGE/Third-party notices.txt"
else
  cp "$ROOT/THIRD_PARTY_NOTICES.md" "$STAGE/Third-party notices.txt"
fi
ln -s /Applications "$STAGE/Applications"
cp "$STAGE/Classic webOS.app/Contents/Resources/ClassicWebOS.icns" "$STAGE/.VolumeIcon.icns"

# GPL-3.0 distribution: ship the complete corresponding source beside the app.
if [ -n "${WEBOS_SOURCE_TREE:-}" ]; then
  [ -d "$WEBOS_SOURCE_TREE" ] || { echo "error: WEBOS_SOURCE_TREE is not a directory" >&2; exit 1; }
  mkdir -p "$STAGE/Source"
  rsync -a --exclude='.git' "$WEBOS_SOURCE_TREE/" "$STAGE/Source/"
fi
{
  echo "Classic webOS ${VERSION} (${ARCH})"
  echo
  echo "This disk image contains a GPL-3.0-only application."
  echo "Source: ${WEBOS_SOURCE_URL:-https://github.com/HEARTU2/webOSonmac}"
  echo "Revision: ${WEBOS_SOURCE_REV:-see the published release}"
  echo
  if [ -d "$STAGE/Source" ]; then
    echo "Its complete corresponding source is in the Source folder."
  else
    echo "Its corresponding source is not on this image; get that revision from the"
    echo "address above."
  fi
  echo "Licence: GNU GPL version 3 only."
  echo "No webOS system images are included."
} > "$STAGE/Source.txt"

OUT="$ROOT/app/build/webosonmac-v${VERSION}-${ARCH}.dmg"
rm -f "$OUT"
# The mounted volume shows its icon only if a Finder flag is set on its root,
# which needs one writable pass before compression.
hdiutil create -quiet -volname "Classic webOS" -srcfolder "$STAGE" -format UDRW "$WORK/writable.dmg"
mkdir "$WORK/volume"
hdiutil attach -quiet -nobrowse -mountpoint "$WORK/volume" "$WORK/writable.dmg"
MOUNTED="$WORK/volume"
xattr -wx com.apple.FinderInfo 0000000000000000040000000000000000000000000000000000000000000000 "$MOUNTED"
hdiutil detach -quiet "$MOUNTED"
MOUNTED=""
hdiutil convert -quiet "$WORK/writable.dmg" -format UDZO -o "$OUT"
echo "built $OUT"
echo "note: unsigned and not notarized; Gatekeeper may require a manual open."
