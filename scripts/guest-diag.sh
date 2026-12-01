#!/bin/sh
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Diagnostic probe run inside the webOS SDK emulator guest at boot.
# Writes findings to /var/log/diag.txt, then powers the guest off.
# Installed only into disposable debug images (never into the base image).

exec > /var/log/diag.txt 2>&1
echo "=== webos-on-apple-silicon guest diagnostic ==="
date -u
uname -a
echo
echo "--- framebuffer ---"
ls -l /dev/fb* 2>&1
cat /proc/fb 2>&1
cat /sys/class/graphics/fb0/virtual_size 2>&1
cat /sys/class/graphics/fb0/bits_per_pixel 2>&1
echo
echo "--- reading /dev/fb0 first 64 bytes ---"
dd if=/dev/fb0 bs=64 count=1 2>&1 | od -An -tx1 | head -4
echo
echo "--- input devices ---"
ls -l /dev/input 2>&1
cat /proc/bus/input/devices 2>&1 | head -40
echo
echo "--- modules ---"
cat /proc/modules 2>&1
echo
echo "--- processes ---"
ps aux 2>&1 | head -60
echo
echo "--- memory ---"
cat /proc/meminfo 2>&1 | head -5
echo
echo "--- upstart job states ---"
initctl list 2>&1 | head -60
echo
echo "--- LunaSysMgr real binary run with strace (25s) ---"
export HOME=/var/home/root
export LD_PRELOAD=/usr/lib/libptmalloc3.so
( strace -f -tt -o /var/log/luna.strace /usr/bin/LunaSysMgr.real -s > /var/log/luna-real.log 2>&1 & echo $! > /tmp/lr.pid )
sleep 18
echo "pid $(cat /tmp/lr.pid)"
ps aux 2>&1 | grep -iE "luna|webapp|webkit|browser" | grep -v grep
kill -9 $(cat /tmp/lr.pid) 2>/dev/null
echo "--- luna-real.log ---"
head -40 /var/log/luna-real.log 2>&1
echo "--- luna.strace tail (last 60 lines) ---"
tail -60 /var/log/luna.strace 2>&1
echo
echo "--- /var/log/lunasysmgr.log ---"
head -60 /var/log/lunasysmgr.log 2>&1
echo
echo "--- running LunaSysMgr manually (30s) ---"
export HOME=/var/home/root
export LD_PRELOAD=/usr/lib/libptmalloc3.so
( /usr/bin/LunaSysMgr -s > /var/log/luna-manual.log 2>&1 & echo $! > /tmp/luna.pid )
sleep 25
echo "luna pid: $(cat /tmp/luna.pid 2>/dev/null)"
ps aux 2>&1 | grep -iE "luna|webapp|webkit|browser" | grep -v grep
echo "--- luna-manual.log ---"
cat /var/log/luna-manual.log 2>&1 | head -60
echo "--- killing luna ---"
kill -9 $(cat /tmp/luna.pid 2>/dev/null) 2>/dev/null
echo
echo "--- dmesg tail ---"
dmesg 2>&1 | tail -40
echo
echo "=== diag complete ==="
sync
echo "=== powering off ==="
poweroff -f
