#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Inspect the real signed app, not only repository source text."""
import hashlib
import json
import pathlib
import plistlib
import re
import struct
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "scripts" / "tools"))
from check import FIRMWARE  # noqa: E402
import fetch  # noqa: E402
import licences  # noqa: E402

# usage: tests/distribution.py [APP [DISK-IMAGE]]
app = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "app/build/WebOS Emulator.app").resolve()
image = pathlib.Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else None
repository = pathlib.Path(__file__).resolve().parents[1]
resources = app / "Contents/Resources"
allowed_runtime = {
    "webos", "configs/versions.json", "guest/touchinject.c", "guest/touchshim.c",
    "guest/build/touchinject", "guest/build/libwebos_touchshim.so",
    *{f"scripts/{name}" for name in ["guest_image.py", "image_download.py", "patch-vgabios.py", "build-vgabios.sh", "make-devshell-image.sh", "build-touchinject.sh", "patch-touchpanel.py", "overlay-guard.py"]},
}
checks = []
def check(name, condition):
    checks.append({"name": name, "pass": bool(condition)})

info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
check("beta bundle identity", info["CFBundleIdentifier"] == "io.github.heartu2.webosonmac" and info["CFBundleShortVersionString"] == "0.2.0")
files = [p for p in app.rglob("*") if p.is_file()]
# The only exception: the emulator's own firmware, where bundled tools keep it.
firmware = {resources / "Tools/share/qemu" / name for name in FIRMWARE}
check("no vendor disks, archives, generated ROMs or packages", not any(p.suffix.lower() in {".ova", ".vmdk", ".iso", ".qcow2", ".zip", ".ipk", ".bin"} and p not in firmware for p in files))
runtime = resources / "Runtime"
actual = {p.relative_to(runtime).as_posix() for p in runtime.rglob("*") if p.is_file()}
check("complete runtime allowlist", actual == allowed_runtime)
check("runtime resources contain no symlinks", not any(p.is_symlink() for p in runtime.rglob("*")))
check("app icon present", info.get("CFBundleIconFile") == "ClassicWebOS" and (resources / "ClassicWebOS.icns").is_file())
check("redistribution notices present", (resources / "THIRD_PARTY_NOTICES.md").is_file())
check("licence text present", (resources / "LICENSE").is_file()
      and "GNU GENERAL PUBLIC LICENSE" in (resources / "LICENSE").read_text()
      and "Version 3" in (resources / "LICENSE").read_text())
# An app that carries tools: every file of theirs listed with its component, the
# licence texts of every component, and notices that name each one.
licence_problems = licences.app_problems(app, fetch.load(fetch.SOURCES))
check("bundled tools come with their licence material", not licence_problems)
result = subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], capture_output=True)
check("strict bundle signature verification", result.returncode == 0)
exe = app / "Contents/MacOS/WebOSEmulator"
linked = subprocess.check_output(["otool", "-L", str(exe)], text=True).splitlines()[1:]
check("frontend links only system runtime libraries", all(line.strip().split(" ")[0].startswith(("/System/", "/usr/lib/")) for line in linked))
# The About window reads the version from the bundle; none is written into the code.
check("no release number written into the executable", not re.search(rb"Classic webOS [0-9]+\.[0-9]+\.[0-9]+", exe.read_bytes()))
check("no personal home paths embedded", not re.search(rb"/Users/(?!Shared/)[^/\0]+/", exe.read_bytes()))
# The first open: the steps that get past Gatekeeper are in the disk image's root, in
# the documentation and in the public README, and each names the two places a person
# has to find. (In a published copy, the README at the top is the public one.)
STEPS = ("Open Anyway", "Privacy & Security")
public_readme = repository / "release/public/README.md"
if not public_readme.is_file():
    public_readme = repository / "README.md"
def says_the_steps(path):
    return path.is_file() and all(words in path.read_text() for words in STEPS)
check("the first-open steps are in the text for the disk image, docs/OPENING.md and the public README",
      all(says_the_steps(path) for path in (repository / "scripts/read-me-first.txt",
                                            repository / "docs/OPENING.md", public_readme)))
if image:
    # Opened read-only, shown nowhere, and always put away again.
    with tempfile.TemporaryDirectory(prefix="webos-distribution-") as where:
        shown = pathlib.Path(where) / "volume"
        shown.mkdir()
        attached = subprocess.run(["hdiutil", "attach", "-readonly", "-nobrowse", "-noverify",
                                   "-noautoopen", "-mountpoint", str(shown), str(image)],
                                  capture_output=True)
        try:
            note = shown / "Read Me First.txt"
            check("the disk image opens", attached.returncode == 0)
            check("the disk image's root holds Read Me First.txt with the first-open steps",
                  says_the_steps(note) and note.read_bytes() == (repository / "scripts/read-me-first.txt").read_bytes())
            background = shown / ".background" / "background.pdf"
            check("the disk image's window has its background (a PDF, sharp on every display) and its layout",
                  background.is_file() and background.read_bytes().startswith(b"%PDF") and (shown / ".DS_Store").is_file())
            def icon_places():
                """Where Finder saved each item's icon: (x, y) from the Iloc records of .DS_Store."""
                data = (shown / ".DS_Store").read_bytes() if (shown / ".DS_Store").is_file() else b""
                places = {}
                for item in (shown.iterdir()):
                    raw = item.name.encode("utf-16-be")
                    at = data.find(raw + b"Iloc")
                    if at >= 0:
                        offset = at + len(raw) + 12
                        places[item.name] = struct.unpack(">ii", data[offset:offset + 8])
                return places
            places = icon_places()
            check("the disk image puts the app and Applications where the background's arrow points, and every icon in view",
                  places.get("Classic webOS.app") == (170, 150) and places.get("Applications") == (510, 150)
                  and all(0 < x < 680 and 0 < y < 540 for x, y in places.values())
                  and len(places) >= 6)
            check("the disk image's root holds the licence, the notices and the source note",
                  all((shown / name).is_file() for name in ("Licence.txt", "Third-party notices.txt", "Source.txt")))
        finally:
            if attached.returncode == 0:
                subprocess.run(["hdiutil", "detach", "-quiet", str(shown)], capture_output=True)
report = {"suite": "distribution-artifact", "app": str(app), "executable_sha256": hashlib.sha256(exe.read_bytes()).hexdigest(), "checks": checks, "licence_problems": licence_problems, "passed": sum(c["pass"] for c in checks), "failed": sum(not c["pass"] for c in checks)}
print(json.dumps(report, indent=2, sort_keys=True))
sys.exit(bool(report["failed"]))
