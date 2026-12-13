#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Boot all three webOS versions on disposable devices and run the live checks.
#
#   tests/live/run.sh <archives-folder> <work-folder> [--tools DIR | --bundled DIR]
#
# <archives-folder>  holds the three SDK archives. They are copied, never changed.
# <work-folder>      a folder outside the repository, not used by an earlier run.
#                    Everything is built and written there; the results are in
#                    <work-folder>/evidence.
# --tools DIR        prepare and run with DIR/bin and DIR/python/bin ahead of the
#                    system folders on PATH, and DIR/bin as the app's tool folder.
#                    The app itself still looks in the usual Homebrew folders for
#                    anything it does not find in DIR/bin.
# --bundled DIR      build the app with the tools in DIR inside it (a prefix made
#                    by scripts/tools/build.sh), as it is released. The app and
#                    the harness run with no tool folder preference and only the
#                    system folders on PATH; the harness reaches the very tools in
#                    the app. The run also fails if a file in the app was added,
#                    removed or written, or if its signature no longer verifies.
#
# Takes about 15 minutes. Needs the command line tools, a git checkout (only
# tracked source is built), lld if the checkout has no built guest helpers, and no
# QEMU machine running. Exit status 0 means every check passed on every version:
# each harness left with status 0 and wrote its "RESULT PASS" line.
set -euo pipefail

VERSIONS="1.4.5 2.2.4 3.0.5"
# 1.4.5 starts from the boot disc that comes with 2.2.4, so 2.2.4 is made first.
PREPARE_ORDER="2.2.4 1.4.5 3.0.5"
# A name of its own, so that the app's real preferences are neither read nor changed.
BUNDLE_ID="localhost.validation.webos-diagnostic"
MADE="data source archives device-app harness evidence"  # inside the work folder

archive_name() {
  case "$1" in
    1.4.5) echo "SDK 1.4.5.465.vmdk.zip" ;;
    2.2.4) echo "webOS.2.2.4.480x800.ova" ;;
    3.0.5) echo "webOS.3.0.5.676.Touchpad.ova" ;;
  esac
}

usage() { echo "usage: tests/live/run.sh <archives-folder> <work-folder> [--tools DIR | --bundled DIR]" >&2; exit 2; }
refuse() { echo "refusing: $1" >&2; exit 1; }
die() { echo "ERROR: $1" >&2; exit 1; }

# One machine at a time, whichever kind and whoever started it.
no_other_machine() {
  if pgrep -f qemu-system >/dev/null; then die "a machine is already running; stop it first"; fi
}

# Every entry of an app with its kind, mode, size and time of last change, and the
# contents of every file: whatever is written, added or removed shows up.
app_listing() {
  (cd "$1" && find . -exec stat -f '%N|%HT|%Lp|%z|%Fm' {} + && find . -type f -exec shasum -a 256 {} +) \
    | LC_ALL=C sort
}

# The path with every symbolic link followed, whether or not it exists yet.
resolve() { python3 -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$1"; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# True when the resolved path $1 is the folder $2 or lies inside it. The usual
# macOS file system ignores case, so names are compared that way, and folders
# that exist are compared by identity as well.
within() {
  local path="$1" folder="$2"
  case "$(lower "$path")/" in "$(lower "$folder")"/*) return 0 ;; esac
  while [ "$path" != / ]; do
    if [ "$path" -ef "$folder" ]; then return 0; fi
    path="$(dirname "$path")"
  done
  return 1
}

TOOLS=""
BUNDLED=""
if [ $# -eq 4 ] && [ -n "$4" ]; then
  case "$3" in
    --tools) TOOLS="$4" ;;
    --bundled) BUNDLED="$4" ;;
    *) usage ;;
  esac
elif [ $# -ne 2 ]; then
  usage
fi
[ -n "$1" ] && [ -n "$2" ] || usage

HERE="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
# From here on only the resolved path is used: what is checked is what is written.
WORK="$(resolve "$2")"

# Nothing may be made before all of these have passed.
if within "$WORK" "$ROOT"; then refuse "the work folder $WORK is in the repository"; fi
# HOME can be changed; the app looks in the account's own home folder.
ACCOUNT_HOME="$(id -P | cut -d: -f9)"
for home in "${HOME:-$ACCOUNT_HOME}" "$ACCOUNT_HOME"; do
  OWNER_DATA="$(resolve "$home/Library/Application Support/Classic webOS")"
  if within "$WORK" "$OWNER_DATA"; then refuse "the work folder $WORK is in the app's data folder"; fi
done
for name in $MADE; do
  if [ -e "$WORK/$name" ] || [ -L "$WORK/$name" ]; then
    refuse "$WORK already contains $name, perhaps from an earlier run; choose a new work folder"
  fi
done

for version in $VERSIONS; do
  [ -f "$1/$(archive_name "$version")" ] || die "missing archive: $1/$(archive_name "$version")"
done
ARCHIVE_SOURCE="$(resolve "$1")"
if [ -n "$TOOLS" ]; then
  TOOLS="$(resolve "$TOOLS")"
  # The app falls back to other installed tools, which would prove nothing about these.
  for tool in qemu-system-i386 qemu-img debugfs e2fsck; do
    [ -x "$TOOLS/bin/$tool" ] || die "the tools folder has no program bin/$tool: $TOOLS"
  done
fi
if [ -n "$BUNDLED" ]; then
  BUNDLED="$(resolve "$BUNDLED")"
  for tool in bin/qemu-system-i386 bin/qemu-img bin/debugfs bin/e2fsck python/bin/python3; do
    [ -x "$BUNDLED/$tool" ] || die "the tools folder has no program $tool: $BUNDLED"
  done
  # A chosen folder would come before the app's own tools. The harness reads its
  # preferences under its own name.
  for domain in "$BUNDLE_ID" webos-live; do
    for key in DependencyDirectory FirmwareDirectory; do
      if defaults read "$domain" "$key" >/dev/null 2>&1; then
        die "a preference chooses other tools ($domain $key); remove it first"
      fi
    done
  done
fi
CHECKOUT="$(git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null || true)"
[ -n "$CHECKOUT" ] && [ "$CHECKOUT" -ef "$ROOT" ] || die "$ROOT is not a git checkout"
no_other_machine

SOURCE="$WORK/source"
HARNESS="$WORK/harness"
EVIDENCE="$WORK/evidence"
BUILT_APP="$SOURCE/app/build/WebOS Emulator.app"
DEVICE_APP="$WORK/device-app/WebOS Emulator.app"

# Ends only machines that this run started: the process named in a pid file of one
# of its devices, and only if that process is QEMU working on that same device.
stop_machines() {
  local file pid device
  for file in "$WORK"/data/Devices/*/state/*.pid; do
    [ -f "$file" ] || continue
    pid="$(tr -cd '0-9' < "$file")"
    device="$(basename "$(dirname "$(dirname "$file")")")"
    [ -n "$pid" ] || continue
    case "$(ps -ww -p "$pid" -o command= 2>/dev/null || true)" in
      *qemu-system-i386*"$device"*)
        echo "stopping the machine this run left behind (process $pid)" >&2
        kill "$pid" 2>/dev/null || true ;;
    esac
  done
}
completed=""  # set once there is a result to report
cleanup() {
  local status=$?
  stop_machines
  if defaults read "$BUNDLE_ID" >/dev/null 2>&1; then
    defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
  fi
  # The bash that macOS has reports status 0 here when "set -u" stops the script.
  if [ -z "$completed" ] && [ "$status" -eq 0 ]; then
    echo "ERROR: the run stopped before it had a result" >&2
    exit 1
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$WORK"
for name in $MADE; do
  [ "$name" = data ] || mkdir "$WORK/$name"  # the app makes its data folder
done

echo "copying tracked source to $SOURCE"
git -C "$ROOT" ls-files -z -- app configs guest scripts webos LICENSE THIRD_PARTY_NOTICES.md \
  > "$EVIDENCE/source-files"
while IFS= read -r -d '' file; do
  mkdir -p "$SOURCE/$(dirname "$file")"
  cp -p "$ROOT/$file" "$SOURCE/$file"
done < "$EVIDENCE/source-files"

echo "building the app"
# Set either way, so that an inherited WEBOS_TOOLS never decides what is tested.
WEBOS_TOOLS="$BUNDLED" "$SOURCE/scripts/build-app.sh" > "$EVIDENCE/build.txt" 2>&1 \
  || die "the app did not build; see $EVIDENCE/build.txt"
if [ -n "$BUNDLED" ] && [ ! -x "$BUILT_APP/Contents/Resources/Tools/bin/qemu-system-i386" ]; then
  die "the app was built without the tools; see $EVIDENCE/build.txt"
fi
python3 "$SOURCE/scripts/build-ipk.py" "$SOURCE/guest/apps/hello-webos" "$HARNESS/hello-webos.ipk"

echo "building the harness"
cp "$HERE/live.swift" "$HARNESS/main.swift"
swiftc -O -swift-version 5 -target arm64-apple-macosx13.0 -package-name webos \
  -framework Cocoa -framework ImageIO -framework UniformTypeIdentifiers \
  "$SOURCE"/app/Sources/Core/*.swift "$SOURCE"/app/Sources/WebOS/*.swift "$HARNESS/main.swift" \
  -o "$HARNESS/webos-live" > "$EVIDENCE/build-harness.txt" 2>&1 \
  || die "the harness did not build; see $EVIDENCE/build-harness.txt"
cp -Rp "$BUILT_APP/Contents/Resources/Runtime" "$HARNESS/Runtime"

cp -Rp "$BUILT_APP" "$DEVICE_APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$DEVICE_APP/Contents/Info.plist"
codesign --force --sign - "$DEVICE_APP"
codesign --verify --deep --strict "$DEVICE_APP"
if [ -n "$BUNDLED" ]; then
  # The harness's own folder is its bundle. A link to the app's tools makes every
  # tool it runs one inside the app.
  ln -s "$DEVICE_APP/Contents/Resources/Tools" "$HARNESS/Tools"
  app_listing "$DEVICE_APP" > "$EVIDENCE/app-before.txt"
fi

echo "copying the archives"
for version in $VERSIONS; do
  name="$(archive_name "$version")"
  # A clone where the file system allows it, otherwise an ordinary copy.
  cp -c "$ARCHIVE_SOURCE/$name" "$WORK/archives/$name" 2>/dev/null \
    || cp "$ARCHIVE_SOURCE/$name" "$WORK/archives/$name"
done

export WEBOS_DATA_ROOT="$WORK/data"
# Settings that would point the app at other files or tools than the ones under test.
unset WEBOS_ROOT WEBOS_E2FS_BIN QEMU_VGABIOS
RUN_PATH="$PATH"
APP_OPTIONS=()
unset WEBOS_LIVE_BUNDLED
if [ -n "$TOOLS" ]; then
  RUN_PATH="$TOOLS/bin:$TOOLS/python/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  APP_OPTIONS=(-DependencyDirectory "$TOOLS/bin")  # read as the app's tool folder preference
elif [ -n "$BUNDLED" ]; then
  RUN_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
  export WEBOS_LIVE_BUNDLED=1  # the harness then refuses tools from anywhere else
fi

for version in $PREPARE_ORDER; do
  echo "preparing webOS $version"
  # (The odd-looking expansion is for an empty list in the old bash macOS has.)
  PATH="$RUN_PATH" "$DEVICE_APP/Contents/MacOS/WebOSEmulator" \
    --prepare-device "$version" --archive "$WORK/archives/$(archive_name "$version")" \
    --name "Live $version" ${APP_OPTIONS[@]+"${APP_OPTIONS[@]}"} \
    > "$EVIDENCE/prepare-$version.txt" 2>&1 \
    || { cat "$EVIDENCE/prepare-$version.txt" >&2; die "webOS $version could not be prepared"; }
done

failed=""
for version in $VERSIONS; do
  no_other_machine
  echo "running webOS $version"
  status=0
  PATH="$RUN_PATH" "$HARNESS/webos-live" "$version" "$HARNESS/hello-webos.ipk" "$EVIDENCE" \
    ${APP_OPTIONS[@]+"${APP_OPTIONS[@]}"} 2>&1 | tee "$EVIDENCE/live-$version.txt" \
    || status=$?
  # The harness writes "<seconds> <version> RESULT PASS" after its last check.
  if [ "$status" -ne 0 ] \
    || ! grep -qE "^ *[0-9.]+ ${version//./[.]} RESULT PASS$" "$EVIDENCE/live-$version.txt"; then
    failed="$failed $version"
  fi
  stop_machines  # a harness that died must not leave its machine to the next one
done

echo
for version in $VERSIONS; do
  # Result lines read "<seconds> <version> PASS <check>".
  passed="$(grep -cE '^ *[0-9.]+ [0-9.]+ PASS ' "$EVIDENCE/live-$version.txt" || true)"
  broken="$(grep -cE '^ *[0-9.]+ [0-9.]+ FAIL ' "$EVIDENCE/live-$version.txt" || true)"
  echo "webOS $version: $passed checks passed, $broken failed"
done
app_failed=""
if [ -n "$BUNDLED" ]; then
  app_listing "$DEVICE_APP" > "$EVIDENCE/app-after.txt"
  if ! diff "$EVIDENCE/app-before.txt" "$EVIDENCE/app-after.txt" > "$EVIDENCE/app-changes.txt"; then
    echo "FAIL: the app changed while it was used; see $EVIDENCE/app-changes.txt"
    app_failed=yes
  fi
  if ! codesign --verify --deep --strict "$DEVICE_APP" > "$EVIDENCE/app-signature.txt" 2>&1; then
    echo "FAIL: the app's signature does not verify; see $EVIDENCE/app-signature.txt"
    app_failed=yes
  fi
  [ -n "$app_failed" ] || echo "the app is unchanged and its signature verifies"
fi
completed=yes
if [ -n "$failed" ]; then
  echo "FAIL:$failed; see $EVIDENCE"
  exit 1
fi
[ -z "$app_failed" ] || exit 1
echo "PASS: every version; see $EVIDENCE"
