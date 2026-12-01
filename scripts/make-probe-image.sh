#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Build a disposable probe image.
#
# The probe is invoked synchronously from the `finish` upstart job (the one job
# verified to always run on this image).  It captures framebuffer/input/process
# state plus an strace of the real LunaSysMgr, writes everything to /var/log,
# syncs and powers off.
#
# Usage: scripts/make-probe-image.sh [out.qcow2]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASE="$ROOT/images/work/webos224-base.qcow2"
OUT="${1:-$ROOT/images/work/webos224-probe.qcow2}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export PATH="/opt/homebrew/opt/e2fsprogs/sbin:$PATH"

cp "$BASE" "$OUT"
python3 "$ROOT/scripts/guest_image.py" extract "$OUT" "$WORK/part.img" >/dev/null
guest_install() { python3 "$ROOT/scripts/guest_image.py" install "$WORK/part.img" "$@"; }

guest_install "$ROOT/scripts/guest-probe.sh" /usr/bin/guest-probe.sh 0100755

# Hook the probe into the finish job, synchronously, before "end script".
python3 "$ROOT/scripts/guest_image.py" dump "$WORK/part.img" /etc/event.d/finish "$WORK/finish"
python3 - "$WORK/finish" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
if "guest-probe.sh" not in s:
    idx = s.rfind("end script")
    hook = ("\n    # webos-on-apple-silicon diagnostic probe "
            "(disposable debug image only)\n"
            "    /bin/sh /usr/bin/guest-probe.sh\n\n")
    s = s[:idx] + hook + s[idx:]
    open(p, "w").write(s)
PY
guest_install "$WORK/finish" /etc/event.d/finish 0100644

# Belt and braces: also install the probe behind the LunaSysMgr path, which the
# stock LunaSysMgr job is known to exec.  The probe itself is guarded so it only
# runs once.
python3 "$ROOT/scripts/guest_image.py" dump "$WORK/part.img" /usr/bin/LunaSysMgr "$WORK/LunaSysMgr.real"
guest_install "$WORK/LunaSysMgr.real" /usr/bin/LunaSysMgr.real 0100755
cat > "$WORK/wrapper" <<'W'
#!/bin/sh
exec /bin/sh /usr/bin/guest-probe.sh
W
guest_install "$WORK/wrapper" /usr/bin/LunaSysMgr 0100755

python3 "$ROOT/scripts/guest_image.py" merge "$OUT" "$WORK/part.img" "$OUT" >/dev/null
echo "built $OUT"
