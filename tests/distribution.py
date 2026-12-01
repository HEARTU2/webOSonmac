#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Inspect the real signed app, not only repository source text."""
import hashlib
import json
import pathlib
import plistlib
import re
import subprocess
import sys

app = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "app/build/WebOS Emulator.app").resolve()
resources = app / "Contents/Resources"
allowed_runtime = {
    "webos", "configs/versions.json", "guest/touchinject.c", "guest/touchshim.c",
    "guest/build/touchinject", "guest/build/libwebos_touchshim.so",
    *{f"scripts/{name}" for name in ["guest_image.py", "patch-vgabios.py", "build-vgabios.sh", "make-devshell-image.sh", "build-touchinject.sh", "patch-touchpanel.py", "overlay-guard.py"]},
}
checks = []
def check(name, condition):
    checks.append({"name": name, "pass": bool(condition)})

info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
check("beta bundle identity", info["CFBundleIdentifier"] == "io.github.heartu2.webosonmac" and info["CFBundleShortVersionString"] == "0.1.0")
files = [p for p in app.rglob("*") if p.is_file()]
check("no vendor disks, archives, generated ROMs or packages", not any(p.suffix.lower() in {".ova", ".vmdk", ".iso", ".qcow2", ".zip", ".ipk", ".bin"} for p in files))
runtime = resources / "Runtime"
actual = {p.relative_to(runtime).as_posix() for p in runtime.rglob("*") if p.is_file()}
check("complete runtime allowlist", actual == allowed_runtime)
check("runtime resources contain no symlinks", not any(p.is_symlink() for p in runtime.rglob("*")))
check("app icon present", info.get("CFBundleIconFile") == "ClassicWebOS" and (resources / "ClassicWebOS.icns").is_file())
check("redistribution notices present", (resources / "THIRD_PARTY_NOTICES.md").is_file())
check("licence text present", (resources / "LICENSE").is_file()
      and "GNU GENERAL PUBLIC LICENSE" in (resources / "LICENSE").read_text()
      and "Version 3" in (resources / "LICENSE").read_text())
result = subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], capture_output=True)
check("strict bundle signature verification", result.returncode == 0)
exe = app / "Contents/MacOS/WebOSEmulator"
linked = subprocess.check_output(["otool", "-L", str(exe)], text=True).splitlines()[1:]
check("frontend links only system runtime libraries", all(line.strip().split(" ")[0].startswith(("/System/", "/usr/lib/")) for line in linked))
check("no personal home paths embedded", not re.search(rb"/Users/(?!Shared/)[^/\0]+/", exe.read_bytes()))
report = {"suite": "distribution-artifact", "app": str(app), "executable_sha256": hashlib.sha256(exe.read_bytes()).hexdigest(), "checks": checks, "passed": sum(c["pass"] for c in checks), "failed": sum(not c["pass"] for c in checks)}
print(json.dumps(report, indent=2, sort_keys=True))
sys.exit(bool(report["failed"]))
