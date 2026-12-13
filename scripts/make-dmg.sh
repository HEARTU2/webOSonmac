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
#   WEBOS_TOOL_SOURCES_NAME  file name of the release's tool-source archive; release/package.py
#                      sets it, because only a release attaches one. Without it the
#                      image does not say the tools' sources are published with it.
#   WEBOS_DMG_VERSION  version in the filename (defaults to 0.2.0)
#   WEBOS_TOOLS        passed on to build-app.sh; an app that carries tools must
#                      pass scripts/audit-artifact.py, or no image is made
#   WEBOS_DMG_LAYOUT   0 leaves out the window layout (background and icon places),
#                      which asks Finder to open the image and, the first time, asks the
#                      person at the Mac to let this program control Finder. Anything
#                      else lays the window out; a release image has it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${WEBOS_DMG_VERSION:-0.2.0}"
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
# Other projects' tools are only passed on with their licence material, which the
# audit asks for. Asked of the staged copy: that is what goes into the image.
TOOLS="$STAGE/Classic webOS.app/Contents/Resources/Tools"
if [ -e "$TOOLS" ]; then
  /usr/bin/python3 -I -B "$ROOT/scripts/audit-artifact.py" "$STAGE/Classic webOS.app"
fi
cp "$ROOT/LICENSE" "$STAGE/Licence.txt"
# What a person needs to read before the first open: the project notice and how to
# get past Gatekeeper. It sits in the image's root, beside the app.
cp "$ROOT/scripts/read-me-first.txt" "$STAGE/Read Me First.txt"
if [ -f "$ROOT/release/public/THIRD_PARTY_NOTICES.md" ]; then
  cp "$ROOT/release/public/THIRD_PARTY_NOTICES.md" "$STAGE/Third-party notices.txt"
else
  cp "$ROOT/THIRD_PARTY_NOTICES.md" "$STAGE/Third-party notices.txt"
fi
ln -s /Applications "$STAGE/Applications"
cp "$STAGE/Classic webOS.app/Contents/Resources/ClassicWebOS.icns" "$STAGE/.VolumeIcon.icns"
# The window's background: a PDF, so that it is sharp on every display (see the script).
mkdir "$STAGE/.background"
/usr/bin/swift "$ROOT/scripts/make-dmg-background.swift" "$WORK/art"
cp "$WORK/art/background.pdf" "$STAGE/.background/background.pdf"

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
  if [ -e "$TOOLS" ]; then
    echo
    echo "The app also carries other projects' tools under their own licences, listed"
    echo "in Third-party notices.txt. Their licence texts are inside the app, in"
    if [ -n "${WEBOS_TOOL_SOURCES_NAME:-}" ]; then
      echo "Contents/Resources/Licences. Their sources and the scripts that build them"
      echo "are published with this release as ${WEBOS_TOOL_SOURCES_NAME}."
    else
      echo "Contents/Resources/Licences. Releases of this project publish the matching"
      echo "sources and the scripts that build the tools."
    fi
  fi
  echo "No webOS system images are included."
} > "$STAGE/Source.txt"

OUT="$ROOT/app/build/webosonmac-v${VERSION}-${ARCH}.dmg"
rm -f "$OUT"
# The mounted volume shows its icon only if a Finder flag is set on its root,
# which needs one writable pass before compression.
hdiutil create -quiet -volname "Classic webOS" -srcfolder "$STAGE" -format UDRW "$WORK/writable.dmg"
if [ "${WEBOS_DMG_LAYOUT:-1}" = 0 ]; then
  mkdir "$WORK/volume"
  hdiutil attach -quiet -nobrowse -mountpoint "$WORK/volume" "$WORK/writable.dmg"
  MOUNTED="$WORK/volume"
else
  # Finder lays out a volume it can see, so this one is not hidden; it is where /Volumes says.
  hdiutil attach -noverify -noautoopen "$WORK/writable.dmg" > "$WORK/attach.txt"
  MOUNTED="$(awk -F'\t' '/\/Volumes\//{print $NF}' "$WORK/attach.txt" | tail -1)"
  [ "$MOUNTED" = "/Volumes/Classic webOS" ] || { echo "error: the image mounted at '$MOUNTED', not /Volumes/Classic webOS (is another one open?)" >&2; exit 1; }
  # Content is 680 x 540 points; the title bar adds 28 to the window. The app and the
  # Applications link sit where the arrow in the background points; the rest, a row below,
  # from x = 85 to x = 595: Finder shifts every icon when one is closer to the edge than that.
  others=()
  for name in "Read Me First.txt" "Licence.txt" "Third-party notices.txt" "Source.txt" "Source"; do
    [ -e "$STAGE/$name" ] && others+=("$name")
  done
  {
    echo 'tell application "Finder"'
    echo '  tell disk "Classic webOS"'
    echo '    open'
    echo '    delay 2'
    echo '    set current view of container window to icon view'
    echo '    set toolbar visible of container window to false'
    echo '    set statusbar visible of container window to false'
    echo '    set the bounds of container window to {160, 120, 840, 688}'
    echo '    delay 1'
    echo '    set options to the icon view options of container window'
    echo '    set arrangement of options to not arranged'
    echo '    set icon size of options to 80'
    echo '    set text size of options to 12'
    echo '    set background picture of options to file ".background:background.pdf"'
    echo '    delay 1'
    echo '    set position of item "Classic webOS.app" of container window to {170, 150}'
    echo '    set position of item "Applications" of container window to {510, 150}'
    for i in "${!others[@]}"; do
      echo "    set position of item \"${others[$i]}\" of container window to {$(( ${#others[@]} > 1 ? 85 + i * 510 / (${#others[@]} - 1) : 340 )), 468}"
    done
    echo '    delay 1'
    echo '    close'
    echo '    open'
    echo '    update without registering applications'
    echo '    delay 3'
    echo '    close'
    echo '  end tell'
    echo 'end tell'
  } > "$WORK/layout.applescript"
  # A person may be asked to allow this; without an answer it must not wait for ever.
  /usr/bin/perl -e 'alarm 180; exec @ARGV' /usr/bin/osascript "$WORK/layout.applescript" \
    || { echo "error: Finder could not lay the window out. Allow it under System Settings > Privacy & Security > Automation, or build with WEBOS_DMG_LAYOUT=0 for an image without the layout." >&2; exit 1; }
  [ -s "$MOUNTED/.DS_Store" ] || { echo "error: Finder wrote no layout into the image" >&2; exit 1; }
fi
xattr -wx com.apple.FinderInfo 0000000000000000040000000000000000000000000000000000000000000000 "$MOUNTED"
sync
hdiutil detach -quiet "$MOUNTED"
MOUNTED=""
hdiutil convert -quiet "$WORK/writable.dmg" -format UDZO -o "$OUT"
echo "built $OUT"
echo "note: unsigned and not notarized; Gatekeeper may require a manual open."
