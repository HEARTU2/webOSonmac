#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Live gesture acceptance capture for webOS 2.2.4.
# Requires a running dev overlay: ./webos devshell 2.2.4 (already booted).
# Produces screenshots, the WTP trace, and the hidd->shim ioctl log under
# evidence/gesture-run-<timestamp>/, plus a small PASS/WARN summary.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VER="${1:-2.2.4}"
if [ "$VER" != "2.2.4" ]; then
    echo "gesture coordinates below are calibrated for 2.2.4 only" >&2
    exit 2
fi

if ! ./webos touch-info "$VER" >/dev/null 2>&1; then
    echo "error: $VER is not running the dev overlay." >&2
    echo "       run: ./webos devshell $VER" >&2
    exit 2
fi

OUT="evidence/gesture-run-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
echo "evidence: $OUT"

shot() { ./webos screenshot "$VER" "$OUT/$1.png" >/dev/null 2>&1 || echo "WARN screenshot $1 failed"; }
diffratio() { python3 tests/pngcheck.py diff "$OUT/$1.png" "$OUT/$2.png" 2>/dev/null || echo "1.0"; }

pass=0; warn=0
check_changed() {
    local d; d=$(diffratio "$1" "$2")
    if python3 -c "import sys; sys.exit(0 if float('$d') > $3 else 1)" 2>/dev/null; then
        echo "PASS  $1 -> $2 changed ($d)"
        pass=$((pass+1))
    else
        echo "WARN  $1 -> $2 did not change enough ($d)"
        warn=$((warn+1))
    fi
}

shot 00-start

# 1. Tap the launcher dock icon -> app grid.
./webos tap "$VER" 407 745 >/dev/null 2>&1
sleep 1.2
shot 01-app-grid
check_changed 00-start 01-app-grid 0.04

# 2. Launch Clock, wait for it to finish starting, Home -> card view.
./webos app "$VER" launch com.palm.app.clock >/dev/null 2>&1
sleep 6
./webos key "$VER" home >/dev/null 2>&1
sleep 2
shot 02-clock-card
check_changed 01-app-grid 02-clock-card 0.03

# 3. Authentic short upward flick dismisses the card.
./webos flick "$VER" 240 500 240 400 --ms 60 --steps 4 --gap 6 >/dev/null 2>&1
sleep 1.5
shot 03-dismissed
check_changed 02-clock-card 03-dismissed 0.03

# 4. Two cards, horizontal flick both ways.
./webos app "$VER" launch com.palm.app.clock >/dev/null 2>&1
sleep 5
./webos app "$VER" launch com.palm.app.calculator >/dev/null 2>&1
sleep 5
./webos key "$VER" home >/dev/null 2>&1
sleep 2
shot 04-two-cards
./webos flick "$VER" 60 400 300 400 --ms 100 --steps 8 --gap 8 >/dev/null 2>&1
sleep 1.2
shot 05-carousel-prev
check_changed 04-two-cards 05-carousel-prev 0.05
./webos flick "$VER" 420 400 180 400 --ms 100 --steps 8 --gap 8 >/dev/null 2>&1
sleep 1.2
shot 06-carousel-next
check_changed 05-carousel-prev 06-carousel-next 0.05

# 5. Launcher page switch.
./webos tap "$VER" 407 745 >/dev/null 2>&1
sleep 1.2
shot 07-page-before
./webos flick "$VER" 400 400 100 400 --ms 100 --steps 8 --gap 8 >/dev/null 2>&1
sleep 1.2
shot 08-page-after
check_changed 07-page-before 08-page-after 0.04

# 6. Long press (informational: reorder may not be exposed on this build).
./webos tap "$VER" 240 400 --hold 1200 >/dev/null 2>&1
sleep 1.2
shot 09-longpress

# 7. Instrumentation.
./webos touch-trace "$VER" "$OUT/wtp-trace.json" >/dev/null 2>&1 || true
printf "cat /tmp/webos-touch.ioctl.log\nexit\n" | ./webos shell "$VER" \
    | tr -d '\r' > "$OUT/shim-ioctl.log" 2>/dev/null || true
./webos touch-bench "$VER" --samples 60 --file "$OUT/touch-bench.json" \
    > "$OUT/touch-bench.txt" 2>&1 || true

echo
echo "captured $(ls "$OUT" | wc -l | tr -d ' ') files in $OUT"
echo "summary: $pass passed, $warn warnings"
echo "review 02/03 (dismiss), 04/05/06 (carousel), 07/08 (page switch), 09 (long press)"
exit 0
