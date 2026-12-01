#!/bin/sh
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Boot-time probe for the webOS SDK emulator guest (disposable images only).
#
# Invoked synchronously from the `finish` upstart job, which is the job this
# image reliably runs.  Captures framebuffer/input/process state, starts the
# real LunaSysMgr under strace, then syncs and powers off.
#
# Outputs: /var/log/diag.txt, /var/log/luna.strace, /var/log/luna-real.log,
#          /var/log/fb.raw (raw 480x800x32 framebuffer)

if [ -f /var/log/diag.done ]; then
    exit 0
fi

exec > /var/log/diag.txt 2>&1
say() { echo "$@"; sync; }

say "=== webos-on-apple-silicon guest probe ==="
date -u
uname -a
say
say "--- framebuffer ---"
cat /proc/fb 2>&1
cat /sys/class/graphics/fb0/virtual_size 2>&1
cat /sys/class/graphics/fb0/bits_per_pixel 2>&1
cat /sys/class/graphics/fb0/stride 2>&1
ls -l /dev/fb0 2>&1
say
say "--- framebuffer content ---"
dd if=/dev/fb0 of=/var/log/fb.raw bs=4096 count=400 2>&1
say "fb.raw bytes: $(wc -c < /var/log/fb.raw 2>/dev/null)"
say "fb non-zero bytes: $(od -An -tu1 -v /var/log/fb.raw 2>/dev/null | tr -s ' ' '\\n' | grep -vc '^0$')"
say
say "--- input devices ---"
ls -l /dev/input 2>&1
cat /proc/bus/input/devices 2>&1 | head -40
say
say "--- modules ---"
cat /proc/modules 2>&1
say
say "--- processes ---"
ps aux 2>&1 | head -60
say
say "--- upstart jobs ---"
initctl list 2>&1 | head -80
say
say "--- luna prefs ---"
ls -l /var/luna/preferences 2>&1
cat /var/luna/preferences/sysmgr-args 2>&1
say
say "--- starting real LunaSysMgr under strace ---"
export HOME=/var/home/root
export LD_PRELOAD=/usr/lib/libptmalloc3.so
ARGS="-s `cat /var/luna/preferences/sysmgr-args 2>/dev/null`"
say "args: $ARGS"
strace -f -tt -s 200 -o /var/log/luna.strace /usr/bin/LunaSysMgr.real $ARGS > /var/log/luna-real.log 2>&1 &
LUNA_PID=$!
sleep 30
say "luna pid $LUNA_PID alive? $(ps -p $LUNA_PID >/dev/null 2>&1 && echo yes || echo no)"
ps aux 2>&1 | grep -iE "luna|webapp|webkit|browser" | grep -v grep
say
say "--- luna-real.log (head 60) ---"
head -60 /var/log/luna-real.log 2>&1
say
say "--- luna.strace (tail 150) ---"
tail -150 /var/log/luna.strace 2>&1
say
say "--- /var/log/lunasysmgr.log ---"
head -60 /var/log/lunasysmgr.log 2>&1
say
kill -9 $LUNA_PID 2>/dev/null
say "=== probe complete ==="
touch /var/log/diag.done
sync
sleep 2
poweroff -f
