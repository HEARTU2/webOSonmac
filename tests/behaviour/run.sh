#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Compare what the app does against a stand-in machine with the recorded behaviour.
# No VM runs and no preference or user data is touched. Takes about two minutes.
#
#   tests/behaviour/run.sh            fail if behaviour differs from expected.txt
#   tests/behaviour/run.sh --record   replace expected.txt (review the diff)
#
# Needs no classic webOS device running.
set -euo pipefail
umask 022  # recorded file permissions must not depend on the caller's settings
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
# Assigned on its own so that a failure stops the script. Nested inside `cd`, a
# failed mktemp would leave the current folder as the one removed on exit.
TEMP="$(mktemp -d /tmp/webos-behaviour.XXXXXX)"
trap 'rm -rf "$TEMP"' EXIT
WORK="$TEMP"  # under /tmp, which is a symbolic link; the app must cope
mkdir -p "$WORK/bin/Runtime/configs" "$WORK/bin/Runtime/scripts" "$WORK/bin/Runtime/guest/build" \
         "$WORK/machine" "$WORK/trace"
# The same runtime resources the app bundle carries (see scripts/build-app.sh).
cp "$ROOT/webos" "$WORK/bin/Runtime/webos"
cp "$ROOT/configs/versions.json" "$WORK/bin/Runtime/configs/"
for SCRIPT in guest_image.py image_download.py patch-vgabios.py build-vgabios.sh make-devshell-image.sh build-touchinject.sh patch-touchpanel.py overlay-guard.py; do
  cp "$ROOT/scripts/$SCRIPT" "$WORK/bin/Runtime/scripts/"
done
cp "$ROOT/guest/touchinject.c" "$ROOT/guest/touchshim.c" "$WORK/bin/Runtime/guest/"
if [ ! -f "$ROOT/guest/build/touchinject" ] || [ ! -f "$ROOT/guest/build/libwebos_touchshim.so" ]; then
  "$ROOT/scripts/build-touchinject.sh" >&2
fi
cp "$ROOT/guest/build/touchinject" "$ROOT/guest/build/libwebos_touchshim.so" "$WORK/bin/Runtime/guest/build/"
chmod -R u+rwX,go=rX "$WORK/bin/Runtime"  # nor on how the checkout was made
cp "$HERE/fake_machine.py" "$WORK/machine/qemu-system-i386"
chmod 700 "$WORK/machine/qemu-system-i386"
printf '%s' "$WORK/trace" > "$WORK/machine/trace-dir"

SOURCES=()
while IFS= read -r file; do SOURCES+=("$file"); done \
  < <(find "$ROOT/app/Sources" -name '*.swift' ! -name main.swift | sort)
# The recording includes no self-test code; the driver stands in for it.
cp "$HERE/driver.swift" "$WORK/main.swift"
# BEHAVIOUR_SWIFT_FLAGS adds compiler options, for example -sanitize=thread.
# shellcheck disable=SC2086
swiftc -swift-version 5 -target arm64-apple-macosx13.0 -package-name webos ${BEHAVIOUR_SWIFT_FLAGS:-} \
  -framework Cocoa -framework ImageIO -framework UniformTypeIdentifiers \
  "${SOURCES[@]}" "$WORK/main.swift" -o "$WORK/bin/trace"
TRACE_DIR="$WORK/trace" "$WORK/bin/trace" "$WORK" > "$WORK/driver.log" 2>&1 || {
  grep -E '^FAIL' "$WORK/driver.log" || tail -5 "$WORK/driver.log"
  exit 1
}
python3 "$HERE/normalize.py" "$WORK" > "$WORK/trace.txt"
if [ "${1:-}" = --record ]; then
  cp "$WORK/trace.txt" "$HERE/expected.txt"
  echo "recorded $(wc -l < "$HERE/expected.txt" | tr -d ' ') lines to tests/behaviour/expected.txt"
elif diff -u "$HERE/expected.txt" "$WORK/trace.txt" > "$WORK/difference.txt"; then
  echo "PASS behaviour matches the recording ($(wc -l < "$WORK/trace.txt" | tr -d ' ') lines)"
else
  head -80 "$WORK/difference.txt"
  echo "FAIL behaviour differs from tests/behaviour/expected.txt"
  exit 1
fi
