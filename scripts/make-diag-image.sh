#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Build a disposable diagnostic guest image from the golden base.
#
# Hooks a probe into the `finish` upstart job (the one job we have verified
# always runs on this image - dropbear starts on its "stopped" event).  The
# probe captures framebuffer/input/process state and an strace of LunaSysMgr,
# writes /var/log/diag.txt, syncs, and powers the guest off so the evidence
# survives without a clean ACPI shutdown path.
#
# Usage: scripts/make-diag-image.sh [out.qcow2]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASE="$ROOT/images/work/webos224-base.qcow2"
OUT="${1:-$ROOT/images/work/webos224-diag.qcow2}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

export PATH="/opt/homebrew/opt/e2fsprogs/sbin:$PATH"

cp "$BASE" "$OUT"
python3 "$ROOT/scripts/guest_image.py" extract "$OUT" "$WORK/part.img" >/dev/null
guest_install() { python3 "$ROOT/scripts/guest_image.py" install "$WORK/part.img" "$@"; }

# Install the probe script itself.
guest_install "$ROOT/scripts/guest-diag.sh" /usr/bin/guest-diag.sh 0100755

# A dedicated probe job.  No `task` stanza (this old upstart rejects it), and
# it blocks in its own job, which is harmless for a disposable debug image.
cat > "$WORK/zzzprobe" <<'JOB'
# webos-on-apple-silicon diagnostic probe (disposable debug image only)
start on started LunaSysMgr
script
    sleep 20
    /bin/sh /usr/bin/guest-diag.sh
end script
JOB
guest_install "$WORK/zzzprobe" /etc/event.d/zzzprobe 0100644

python3 "$ROOT/scripts/guest_image.py" merge "$OUT" "$WORK/part.img" "$OUT" >/dev/null
echo "built $OUT"
