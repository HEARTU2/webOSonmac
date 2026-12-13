#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Build the developer / input overlay image.
#
# Adds, without touching the pristine working image:
#   * a root shell over TCP 2323 (tcpsvd) for development
#   * webos-touchd: a virtual input device fed from a FIFO
#   * libwebos_touchshim.so: LD_PRELOAD shim that answers hidd's VirtualBox
#     absolute-mouse ioctl (see guest/touchshim.c)
#   * an upstart job that wires them together and restarts hidd
#
# Usage: scripts/make-devshell-image.sh [out.qcow2]
set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VER="${WEBOS_VERSION:-2.2.4}"
case "$VER" in
  1.4.5) TAG=145; W=320;  H=480  ;;
  2.2.4) TAG=224; W=480;  H=800  ;;
  3.0.5) TAG=305; W=1024; H=768  ;;
  *) echo "unsupported version: $VER" >&2; exit 1 ;;
esac
BASE="$ROOT/images/work/webos${TAG}-base.qcow2"
OUT="${1:-$ROOT/images/work/webos${TAG}-devshell.qcow2}"
REBUILD="${2:-}"
[ "$REBUILD" != "--rebuild-existing" ] || REBUILD="rebuild-existing"
# Never overwrite an in-use disk or silently discard applications/snapshots.
python3 "$ROOT/scripts/overlay-guard.py" "$BASE" "$OUT" "$REBUILD"
DEST="$OUT"
mkdir -p "$(dirname "$DEST")"
WORK="$(mktemp -d "$(dirname "$DEST")/.webos-overlay.XXXXXX")"
OUT="$WORK/overlay.qcow2"
trap 'rm -rf "$WORK"' EXIT
# An app that carries its tools has put them on PATH, and nothing installed may
# stand in for them. Developers use Homebrew's e2fsprogs.
if [ -z "${WEBOS_BUNDLED_TOOLS:-}" ]; then
  export PATH="$PATH:/opt/homebrew/opt/e2fsprogs/sbin"
fi

if [ ! -x "$ROOT/guest/build/touchinject" ] || [ ! -f "$ROOT/guest/build/libwebos_touchshim.so" ]; then
  # The app comes with them; building them takes compilers installed separately.
  if [ -n "${WEBOS_BUNDLED_TOOLS:-}" ]; then
    echo "Reinstall the app: a guest helper in guest/build is missing from it." >&2
    exit 1
  fi
  "$ROOT/scripts/build-touchinject.sh"
fi

cp "$BASE" "$OUT"
python3 "$ROOT/scripts/guest_image.py" extract "$OUT" "$WORK/part.img" >/dev/null
# Every guest write is read back; a write that did not arrive stops the build.
guest_install() { python3 "$ROOT/scripts/guest_image.py" install "$WORK/part.img" "$@"; }

# --- developer shell -------------------------------------------------------
cat > "$WORK/devshell" <<'JOB'
# webos-on-apple-silicon developer shell (opt-in overlay image only)
start on started LunaSysMgr
respawn
exec /usr/bin/tcpsvd 0.0.0.0 2323 /bin/sh -i
JOB

# --- input bring-up --------------------------------------------------------
# The setup runs from hidd's own job, BEFORE hidd execs.  The earlier design
# started a separate job after LunaSysMgr and then "killall hidd"; Luna does
# not reconnect to the respawned hidd, which produced
# "_SendEvent: Connection refused" and left keyboard/touch dead.  Preparing the
# device first means hidd never has to be restarted.
#
# (No separate zzztouch job: its work is inlined into /etc/event.d/hidd.)

guest_install "$WORK/devshell" /etc/event.d/zzzdevshell 0100644

# --- binaries --------------------------------------------------------------
guest_install "$ROOT/guest/build/touchinject" /usr/bin/touchinject 0100755
guest_install "$ROOT/guest/build/libwebos_touchshim.so" /usr/lib/libwebos_touchshim.so 0100755

# --- keep the generic input plugin for the real keyboard --------------------
# HidInputDev is what reliably delivers the physical keyboard (Home/End/typing)
# to Luna.  It must NOT see the virtual touchscreen, or it produces a second,
# competing pointer stream.  The touch device node is moved out of /dev/input
# below, so this plugin never enumerates it.

# --- point the touchpanel plugin at its own device -------------------------
# Point the vendor touchpanel plugin at our virtual device.  The 2.2.4 and
# 3.0.5 binaries open "/dev/input/keypad0"; the older 1.4.5 binary opens
# "/dev/input/event3".  In both cases we replace only that path string with
# "/dev/touchpanel", NUL-padded to the original length.  Never apply the 2.x
# instruction patches to 1.4.5: its binary is different and already uses
# BTN_LEFT in the touch path.
python3 "$ROOT/scripts/guest_image.py" dump "$WORK/part.img" /usr/lib/libhidtouchpanel.so "$WORK/libhidtouchpanel.so"
python3 "$ROOT/scripts/patch-touchpanel.py" "$WORK/libhidtouchpanel.so" "$VER"
guest_install "$WORK/libhidtouchpanel.so" /usr/lib/libhidtouchpanel.so 0100755

# --- prepare input inside hidd's own job -----------------------------------
# hidd must see /dev/vboxadd and /dev/input/touchp0 before it initialises its
# plugins.  Doing this from a later job and then restarting hidd leaves Luna
# connected to a dead event socket ("_SendEvent: Connection refused"), so the
# setup lives in the hidd script immediately before exec.
python3 "$ROOT/scripts/guest_image.py" dump "$WORK/part.img" /etc/event.d/hidd "$WORK/hidd.job"
python3 - "$WORK/hidd.job" "$W $H" <<'PY'
import sys
p, geom = sys.argv[1], sys.argv[2]
s = open(p).read()
setup = r'''
# webos-on-apple-silicon: virtual touchscreen bring-up (opt-in overlay only)
insmod /lib/modules/2.6.26/kernel/drivers/input/misc/uinput.ko 2>/dev/null || true
sleep 1
[ -e /dev/uinput ] || mknod /dev/uinput c 10 223 || true
# libhidtouchpanel.so opens this path and only issues ioctl()s on it; a plain
# file is enough because the LD_PRELOAD shim answers the ioctl.
[ -e /dev/vboxadd ] || : > /dev/vboxadd || true
echo "__GEOM__" > /tmp/webos-touch.geom
if ! ps | grep -q "[t]ouchinject"; then
    ( /usr/bin/touchinject /tmp/touch.fifo >/var/log/touchd.log 2>&1 & )
fi
# The evdev node is not necessarily event${input number} (observed input5 ->
# event4), so read the event* child of the matching input device.
N=""
for i in 1 2 3 4 5 6; do
    sleep 1
    for f in /sys/class/input/input*/name; do
        if grep -q "webOS Virtual Touchscreen" "$f" 2>/dev/null; then
            d=$(dirname "$f")
            for e in "$d"/event*; do
                if [ -e "$e" ]; then N=$(basename "$e"); fi
            done
        fi
    done
    [ -n "$N" ] && break
done
if [ -n "$N" ] && [ -e "/dev/input/$N" ]; then
    # Move the evdev node out of /dev/input so HidInputDev never enumerates it
    # (it scans /dev/input/event*).  The vendor plugin opens /dev/touchpanel.
    mv "/dev/input/$N" /dev/touchpanel 2>/dev/null || ln -sf "$N" /dev/touchpanel
fi

'''
setup = setup.replace('__GEOM__', geom)
if 'libwebos_touchshim' not in s:
    i = s.find('exec /usr/bin/hidd')
    assert i > 0, 'hidd exec line not found'
    s = s[:i] + setup + 'export LD_PRELOAD=/usr/lib/libwebos_touchshim.so\n' + s[i:]
open(p, 'w').write(s)
PY
guest_install "$WORK/hidd.job" /etc/event.d/hidd 0100644

# --- drop the duplicate generic input plugin -------------------------------
# (Removed: HidInputDev is kept for keyboard delivery; the virtual touchscreen
# is moved out of /dev/input in the hidd setup below so it is not enumerated.)

python3 "$ROOT/scripts/guest_image.py" merge "$OUT" "$WORK/part.img" "$OUT" >/dev/null
python3 "$ROOT/scripts/overlay-guard.py" "$BASE" "$DEST" "$REBUILD" --install "$OUT"
touch "$DEST.buildstamp"
echo "built $DEST (dev shell tcp/2323, virtual touchscreen + vboxadd shim)"
