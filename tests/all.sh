#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# The gate: every suite that does not start a webOS guest, one after another, and a
# failure if any of them fails. The suites share a library lock and the same
# scratch folders, so they are never run at the same time, and neither is this
# script (a second copy stops at once).
#
#   tests/all.sh [--no-build] [--image DISK-IMAGE] [--logs FOLDER] [--settings] [--release]
#
#   --no-build   use the app already in app/build (otherwise it is built first)
#   --image F    also check the disk image F (see tests/distribution.py)
#   --logs DIR   keep each suite's output in DIR (default: a new folder under /tmp,
#                named at the end)
#   --settings   print the disk image and log folder that would be used, and stop
#   --release    the gate for a release: needs WEBOS_TOOLS and WEBOS_TOOL_SOURCES, and
#                fails if any test was skipped (the checks of the real tool sources,
#                of TLS verification and of home paths are skipped without them)
#
# Relative paths are taken from the folder the script is run in.
#
# Environment:
#   WEBOS_TOOLS         prefix made by scripts/tools/build.sh. The app is built with
#                       those tools, so that tests/distribution.py can check an app
#                       that carries them, as a release does.
#   WEBOS_TOOL_SOURCES  folder that scripts/tools/fetch.py filled. The tests of the
#                       tool sources and of the release's attached sources use the
#                       real archives with it and skip those checks without it.
#
# Not part of the gate, because they need a running guest or a person: tests/live,
# tests/gestures.sh and tests/doctor.sh. The release/ suites are not in the
# published tree and are skipped there.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

BUILD=1
IMAGE=""
LOGS=""
SETTINGS=0
RELEASE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --no-build) BUILD=0 ;;
    --image) IMAGE="${2:?--image needs a file}"; shift ;;
    --logs) LOGS="${2:?--logs needs a folder}"; shift ;;
    --settings) SETTINGS=1 ;;
    --release) RELEASE=1 ;;
    -h|--help) sed -n 5,34p "$0"; exit 0 ;;
    *) echo "usage: tests/all.sh [--no-build] [--image DISK-IMAGE] [--logs FOLDER] [--settings] [--release]" >&2; exit 2 ;;
  esac
  shift
done

# A release is judged by the tests of the real tools and their sources, so they must be able to run.
if [ "$RELEASE" = 1 ]; then
  [ -n "${WEBOS_TOOLS:-}" ] && [ -d "$WEBOS_TOOLS" ] || { echo "--release needs WEBOS_TOOLS: the prefix made by scripts/tools/build.sh" >&2; exit 2; }
  [ -n "${WEBOS_TOOL_SOURCES:-}" ] && [ -d "$WEBOS_TOOL_SOURCES" ] || { echo "--release needs WEBOS_TOOL_SOURCES: the folder scripts/tools/fetch.py filled" >&2; exit 2; }
fi

# Paths given are relative to where the script was run: made whole before moving
# to the repository.
if [ -n "$IMAGE" ]; then
  [ -f "$IMAGE" ] || { echo "no disk image at $IMAGE" >&2; exit 2; }
  IMAGE="$(CDPATH= cd -- "$(dirname -- "$IMAGE")" && pwd -P)/$(basename -- "$IMAGE")"
fi
if [ -n "$LOGS" ]; then
  # Made whole without being made: --settings creates nothing.
  case "$LOGS" in /*) ;; *) LOGS="$(pwd -P)/$LOGS" ;; esac
fi
if [ "$SETTINGS" = 1 ]; then
  [ -n "$IMAGE" ] && echo "image: $IMAGE"
  [ -n "$LOGS" ] && echo "logs: $LOGS"
  exit 0
fi
cd "$ROOT"

# One copy at a time. The lock names the process that holds it, so that one left by
# a killed run is noticed and replaced.
LOCK="${TMPDIR:-/tmp}/webos-all-tests.lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  holder="$(cat "$LOCK/pid" 2>/dev/null || true)"
  if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
    echo "tests/all.sh is already running (process $holder); two copies share a library lock" >&2
    exit 2
  fi
  rm -rf "$LOCK"
  mkdir "$LOCK" || { echo "cannot take the lock $LOCK" >&2; exit 2; }
fi
echo "$$" > "$LOCK/pid"
trap 'rm -rf "$LOCK"' EXIT

if [ -z "$LOGS" ]; then LOGS="$(mktemp -d "${TMPDIR:-/tmp}/webos-all-tests.XXXXXX")"; fi
mkdir -p "$LOGS"
APP="app/build/WebOS Emulator.app"

names=(); results=(); times=()
# suite NAME COMMAND...: runs one suite and records how it ended.
suite() {
  local name="$1"; shift
  local start=$SECONDS log="$LOGS/$(echo "$name" | tr ' /' '__').log"
  echo "== $name =="
  if "$@" > "$log" 2>&1; then status=PASS; else status=FAIL; fi
  echo "   $status ($((SECONDS - start)) s)  $log"
  [ "$status" = FAIL ] && tail -n 15 "$log" | sed 's/^/   | /'
  names+=("$name"); results+=("$status"); times+=("$((SECONDS - start))")
}
skip() {
  echo "== $1 =="; echo "   SKIP  $2"
  names+=("$1"); results+=("SKIP"); times+=(0)
}

if [ "$BUILD" = 1 ]; then
  suite "build the app" scripts/build-app.sh
elif [ ! -d "$APP" ]; then
  echo "no app in app/build; run without --no-build" >&2
  exit 2
fi

suite "tests/run.sh" tests/run.sh
suite "tests/native.sh" tests/native.sh
suite "tests/runtime.sh" tests/runtime.sh --no-build
suite "tests/behaviour/run.sh" tests/behaviour/run.sh
suite "tests/setup_window.sh" tests/setup_window.sh
suite "tests/welcome_window.sh" tests/welcome_window.sh
if [ -n "$IMAGE" ]; then
  suite "tests/distribution.py" /usr/bin/python3 -B tests/distribution.py "$APP" "$IMAGE"
else
  suite "tests/distribution.py" /usr/bin/python3 -B tests/distribution.py "$APP"
fi
for file in release/test_export.py release/test_package.py; do
  if [ -f "$file" ]; then suite "$file" python3 -B "$file"; else skip "$file" "not in the published tree"; fi
done

echo
echo "== summary =="
failed=0
for i in "${!names[@]}"; do
  printf '%-4s %5s s  %s\n' "${results[$i]}" "${times[$i]}" "${names[$i]}"
  [ "${results[$i]}" = FAIL ] && failed=$((failed + 1))
done
echo "output of every suite: $LOGS"
if [ "$failed" -ne 0 ]; then echo "$failed suite(s) FAILED"; exit 1; fi
if [ "$RELEASE" = 1 ]; then
  # A release is not released on tests that did not run: a suite that was skipped, or one
  # that passed with skipped tests (unittest ends "OK (skipped=N)"), stops it.
  skipped=0
  for i in "${!names[@]}"; do
    if [ "${results[$i]}" = SKIP ]; then echo "release gate: ${names[$i]} was skipped"; skipped=$((skipped + 1)); fi
  done
  for log in "$LOGS"/*.log; do
    if grep -Eq '^OK \(skipped=[1-9]' "$log"; then echo "release gate: tests were skipped in $log: $(grep -E '^OK \(skipped=' "$log")"; skipped=$((skipped + 1)); fi
  done
  if [ "$skipped" -ne 0 ]; then echo "release gate: not passed ($skipped skipped)"; exit 1; fi
  echo "release gate: no test was skipped"
fi
echo "every suite passed"
