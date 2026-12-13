#!/bin/bash
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
# Static + smoke tests that do not require waiting for a full guest boot.
# Run: tests/run.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
pass=0; fail=0; skip=0
ok()   { echo "PASS  $1"; pass=$((pass+1)); }
bad()  { echo "FAIL  $1"; fail=$((fail+1)); }
skipped() { echo "SKIP  $1"; skip=$((skip+1)); }

echo "== host dependency checks =="
for t in qemu-system-i386 qemu-img python3; do
  if command -v "$t" >/dev/null 2>&1; then ok "dependency: $t"; else bad "dependency: $t missing"; fi
done
if [ -x /opt/homebrew/opt/e2fsprogs/sbin/debugfs ] || command -v debugfs >/dev/null 2>&1; then
  ok "dependency: debugfs (e2fsprogs)"
else
  bad "dependency: debugfs missing (brew install e2fsprogs)"
fi

echo
echo "== configuration =="
python3 - <<'PY' && ok "configs/versions.json parses" || bad "configs/versions.json invalid"
import json
c = json.load(open("configs/versions.json"))
assert c["schema"] == 1 and c["versions"]
for name, v in c["versions"].items():
    for k in ("ova_sha256", "vmdk", "boot_iso", "screen", "qemu"):
        assert k in v, k
    assert "ova_url" not in v or isinstance(v["ova_url"], str), name
# every profile has an HTTPS download link (consent is asked before use).
for name, v in c["versions"].items():
    assert v.get("ova_url", "").startswith("https://"), name
assert c["versions"]["1.4.5"]["boot_iso_version"] == "2.2.4"
PY

echo
echo "== VGA ROM patch reproducibility =="
if [ -f configs/vgabios/vgabios-stdvga-original.bin ]; then
  python3 - <<'PY' && ok "patched ROM matches patch script" || bad "patched ROM differs from patch script output"
import subprocess, tempfile, os, hashlib
src = "configs/vgabios/vgabios-stdvga-original.bin"
out = "configs/vgabios/vgabios-stdvga-webos-480x800.bin"
tmp = tempfile.mktemp(suffix=".bin")
subprocess.run(["python3", "scripts/patch-vgabios.py", src, tmp], check=True,
               stdout=subprocess.DEVNULL)
a = hashlib.sha256(open(tmp,'rb').read()).hexdigest()
b = hashlib.sha256(open(out,'rb').read()).hexdigest()
os.unlink(tmp)
assert a == b, (a, b)
rom = open(out,'rb').read()
assert sum(rom) % 256 == 0, "option ROM checksum invalid"
import json
for ver, cfg in json.load(open("configs/versions.json"))["versions"].items():
    path = cfg["qemu"]["vga_rom"]
    assert os.path.exists(path), path
    data = open(path, "rb").read()
    assert sum(data) % 256 == 0, f"option ROM checksum invalid: {path}"
PY
else
  skipped "patched ROM reproducibility (original ROM not cached)"
fi

echo
echo "== CLI =="
if ./webos list >/dev/null 2>&1; then ok "./webos list"; else bad "./webos list"; fi

echo
echo "== input transport invariants =="
python3 - <<'PY' && ok "WTP/1 transport, SYN fix and overlay invariants" || bad "input transport invariants"
import os, re
inj = open("guest/touchinject.c").read()
assert "#define WTP_PORT 2324" in inj
assert "clock_gettime" in inj and "CLOCK_MONOTONIC" in inj
assert "WTP_EV_UP" in inj and "release_touch" in inj
assert "SO_REUSEADDR" in inj and "MSG_NOSIGNAL" in inj
# A restored snapshot may contain a stale client descriptor.  Keep polling the
# nonblocking listener so a new host connection can replace it, and only refresh
# the idle timeout when bytes actually arrive (or a client is accepted).
assert "if (fd_listen >= 0)\n            accept_client();" in inj
assert "last_activity = now_us();\n    rlen +=" in inj
assert "last_activity = now_us();\n    socketcall" in inj
assert "if (fd_client >= 0)\n            last_activity = now_us();" not in inj
# Linux input core drops a SYN with no preceding event: moves must carry ABS.
assert "emit(EV_ABS, ABS_X" in inj and "emit(EV_ABS, ABS_Y" in inj
shim = open("guest/touchshim.c").read()
assert "VBOX_IOCTL_GET_MOUSE" in shim and "0xC0005603" in shim
mk = open("scripts/make-devshell-image.sh").read() + open("scripts/patch-touchpanel.py").read()
assert "/dev/touchpanel" in mk
assert "mv \"/dev/input/$N\" /dev/touchpanel" in mk
assert "HidInputDev" in mk  # generic plugin stays, but must not see touchpanel
host = open("webos").read()
assert "TOUCH_PORT = 2324" in host
assert "hostfwd=tcp:127.0.0.1" in host
assert "0x31435457" in host and "0x31435457" in inj
assert "pkill -f qemu-system-i386" not in host
assert "safe_extract" in host and "symlink not allowed in image archive" in host
# warm resume support in CLI and app, with compatibility metadata
assert "loadvm" in host and "live-save" in host and "quickresume" in host
assert "validate_quick_metadata" in host
# 1.4.5 uses only the verified path remap, never the 2.x instruction patches
mk145 = open("scripts/make-devshell-image.sh").read()
assert "1.4.5) TAG=145" in mk145
patcher = open("scripts/patch-touchpanel.py").read()
assert 'version == "1.4.5"' in patcher and "/dev/input/event3" in patcher
cfg = __import__("json").load(open("configs/versions.json"))["versions"]
assert cfg["1.4.5"]["qemu"]["usb_tablet"] is False
assert cfg["1.4.5"]["boot_iso_version"] == "2.2.4"
# Privileged development access is opt-in in the native frontend.
em = open("app/Sources/WebOS/Emulator.swift").read()
assert "var hostForwards = false" in em
assert "var developerShellEnabled = false" in em
assert "hostfwd=unix:" in em and "paths.touchSocket" in em and "paths.shellSocket" in em
assert not re.search(r"hostfwd=tcp:[^\n]*232[34]", em), "guest services must not be on TCP"
assert 'if useTouchOverlay && developerShellEnabled' in em
app = open("app/Sources/WebOS/Emulator.swift").read()
assert "loadvm" in app and "quickResume" in app
for p in ["scripts/make-devshell-image.sh", "scripts/build-app.sh",
          "scripts/install-app.sh", "scripts/make-dmg.sh",
          "tests/gestures.sh", "tests/run.sh"]:
    assert os.path.exists(p), p
for p in ["app/Sources/App/main.swift", "app/Sources/Core/RFB.swift",
          "app/Sources/WebOS/Emulator.swift", "app/Sources/App/MainWindow.swift",
          "app/Sources/App/DisplayView.swift", "app/Sources/Core/KeyMap.swift",
          "Package.swift"]:
    assert os.path.exists(p), p
# no blanket process killing in automation
for p in ["webos", "scripts/make-devshell-image.sh", "tests/gestures.sh"]:
    s = open(p).read()
    assert "pkill -f qemu" not in s, p
PY

echo
echo "== behavioral backend regressions =="
if python3 -m unittest discover -s tests -p 'test_backend.py' -v; then
  ok "backend data preservation, archive import, patch and snapshot failure behavior"
else
  bad "backend behavior regressions"
fi
if python3 -B -m unittest discover -s tests -p 'test_images.py' -v; then
  ok "image downloader: resume, retries, limits, HTTPS only, clear (loopback server only)"
else
  bad "image downloader"
fi
if command -v clang >/dev/null 2>&1; then
  protocol_work="$(mktemp -d)"
  if clang -O1 -g -fsanitize=address,undefined tests/touch_protocol.c -o "$protocol_work/touch-protocol" && "$protocol_work/touch-protocol"; then
    ok "production WTP parser and scheduler (ASan/UBSan)"
  else
    bad "production WTP parser and scheduler"
  fi
  rm -rf "$protocol_work"
else
  skipped "WTP parser harness requires clang"
fi

echo
echo "== bundled tools =="
if python3 -m unittest discover -s tests -p 'test_tools.py' -v; then
  ok "tool sources pinned and downloads verified"
else
  bad "tool source checks"
fi

echo
echo "== the disk image's window =="
dmg_art="$(mktemp -d)"
if /usr/bin/swift scripts/make-dmg-background.swift "$dmg_art" 2>/dev/null \
   && [ "$(sips -g pixelWidth -g pixelHeight "$dmg_art/background.png" | awk '/pixel/{printf "%s ", $2}')" = "680 540 " ] \
   && head -c 4 "$dmg_art/background.pdf" | grep -q '%PDF' \
   && grep -a -q '/MediaBox *\[ *0 *0 *680 *540' "$dmg_art/background.pdf"; then
  ok "the window background is drawn, 680 x 540 points, as a PDF"
else
  bad "the window background is not drawn as a 680 x 540 PDF"
fi
rm -rf "$dmg_art"
python3 - <<'PY' && ok "the background and the layout say what docs/OPENING.md says" || bad "the DMG background and layout disagree with the opening steps"
art = open("scripts/make-dmg-background.swift").read()
for words in ("Done", "Privacy & Security", "Open Anyway", "administrator", "Read Me First.txt", "Applications"):
    assert words in art, words
layout = open("scripts/make-dmg.sh").read()
for words in ('background picture', '.background:background.pdf', '"Classic webOS.app" of container window', '"Applications" of container window', '{160, 120, 840, 688}'):
    assert words in layout, words
PY

echo
echo "== the gate runs every suite =="
python3 - <<'PY' && ok "tests/all.sh names every suite" || bad "tests/all.sh misses a suite"
import glob
gate = open("tests/all.sh").read()
# Suites that need a running guest or a person are not part of the gate; each is named here on purpose.
not_in_the_gate = {"tests/gestures.sh", "tests/doctor.sh", "tests/all.sh"}
suites = sorted(set(glob.glob("tests/*.sh") + glob.glob("tests/behaviour/run.sh")
                    + glob.glob("release/test_*.py")) - not_in_the_gate)
missing = [s for s in suites if s not in gate]
assert not missing, missing
for s in ("tests/run.sh", "tests/distribution.py"):
    assert s in gate, s
PY

gate_work="$(mktemp -d)"
touch "$gate_work/some image.dmg"
gate_said="$(cd "$gate_work" && "$ROOT/tests/all.sh" --settings --no-build --image "some image.dmg" --logs logs 2>&1)"
if [ "$gate_said" = "image: $(cd "$gate_work" && pwd -P)/some image.dmg
logs: $(cd "$gate_work" && pwd -P)/logs" ] && [ ! -e "$gate_work/logs" ]; then
  ok "tests/all.sh takes relative --image and --logs from the folder it is run in (--settings makes nothing)"
else
  bad "tests/all.sh relative paths: $gate_said"
fi
if (cd "$gate_work" && "$ROOT/tests/all.sh" --settings --no-build --image missing.dmg >/dev/null 2>&1); then
  bad "tests/all.sh accepts a disk image that does not exist"
else
  ok "tests/all.sh refuses a disk image that does not exist"
fi
if (cd "$gate_work" && env -u WEBOS_TOOLS -u WEBOS_TOOL_SOURCES "$ROOT/tests/all.sh" --release --settings >/dev/null 2>&1); then
  bad "tests/all.sh --release runs without the tools and their sources"
else
  ok "tests/all.sh --release refuses to start without WEBOS_TOOLS and WEBOS_TOOL_SOURCES"
fi
mkdir "$gate_work/tools" "$gate_work/sources"
if (cd "$gate_work" && WEBOS_TOOLS="$gate_work/tools" WEBOS_TOOL_SOURCES="$gate_work/sources" "$ROOT/tests/all.sh" --release --settings >/dev/null 2>&1); then
  ok "tests/all.sh --release starts when both are given"
else
  bad "tests/all.sh --release refuses although both are given"
fi
rm -rf "$gate_work"

echo
echo "== shell syntax =="
for s in scripts/make-devshell-image.sh scripts/build-app.sh scripts/install-app.sh scripts/make-dmg.sh tests/gestures.sh tests/run.sh tests/all.sh; do
  if bash -n "$s" 2>/dev/null; then ok "syntax: $s"; else bad "syntax: $s"; fi
done

echo
echo "== native app =="
if [ -x app/build/WebOSEmulator ]; then
  ok "app binary present"
else
  skipped "app not built (run scripts/build-app.sh)"
fi

echo
echo "== images =="
for f in images/original/webOS.2.2.4.480x800.ova; do
  if [ -f "$f" ]; then
    got=$(shasum -a 256 "$f" | awk '{print $1}')
    want=$(python3 -c "import json;print(json.load(open('configs/versions.json'))['versions']['2.2.4']['ova_sha256'])")
    [ "$got" = "$want" ] && ok "OVA present and checksum verified" || bad "OVA checksum mismatch"
  else
    skipped "OVA not present (run ./webos setup 2.2.4)"
  fi
done

echo
echo "== summary: $pass passed, $fail failed, $skip skipped =="
[ "$fail" -eq 0 ]
