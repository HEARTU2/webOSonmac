#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Guest image surgery for the webOS SDK emulator disk.

The SDK emulator disk is a plain MBR disk with a single ext3 partition that
starts at LBA 63.  This helper extracts that partition from a qcow2/raw disk
image, lets you modify it with e2fsprogs' debugfs (which needs no mount and no
root), and writes it back.

Usage:
  guest_image.py extract  <disk.qcow2|disk.raw> <part.img>
  guest_image.py merge    <disk.qcow2|disk.raw> <part.img> [out.qcow2]
  guest_image.py install  <part.img> <host-path> <path-in-guest> <mode, e.g. 0100755>
  guest_image.py dump     <part.img> <path-in-guest> <host-path>
  guest_image.py ls       <part.img> <dir-in-guest>

Requires: qemu-img and e2fsprogs (debugfs). Homebrew e2fsprogs is keg-only;
this script adds /opt/homebrew/opt/e2fsprogs/sbin to PATH itself, unless the app
runs it with the tools it carries (WEBOS_BUNDLED_TOOLS), which are on PATH.
"""
import filecmp
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile

SECTOR = 512
E2FS_BIN = os.environ.get("WEBOS_E2FS_BIN", "/opt/homebrew/opt/e2fsprogs/sbin")


def tool(name):
    resolved = shutil.which(name, path=env()["PATH"])
    if not resolved:
        raise SystemExit(f"missing {name}; choose an e2fsprogs tool directory in Setup")
    return resolved


def env():
    e = dict(os.environ)
    # Honor the setup assistant's selected tool directory. Homebrew is a fallback,
    # but never for an app that carries its own tools.
    if "WEBOS_E2FS_BIN" in e:
        e["PATH"] = E2FS_BIN + ":" + e.get("PATH", "")
    elif "WEBOS_BUNDLED_TOOLS" not in e:
        e["PATH"] = e.get("PATH", "") + ":" + E2FS_BIN
    return e


def run(cmd, **kw):
    return subprocess.run(cmd, check=True, env=env(), **kw)


def disk_info(path):
    """Return (partition_offset_bytes, partition_size_bytes) for partition 1."""
    if path.endswith(".qcow2") or path.endswith(".vmdk"):
        raw = path + ".mbr.tmp"
        run(["qemu-img", "dd", f"if={path}", f"of={raw}", "bs=512", "count=1"],
            capture_output=True)
        with open(raw, "rb") as f:
            mbr = f.read(512)
        os.unlink(raw)
    else:
        with open(path, "rb") as f:
            mbr = f.read(512)
    if mbr[510:512] != b"\x55\xaa":
        raise SystemExit("no MBR signature")
    for i in range(4):
        e = mbr[446 + i * 16: 462 + i * 16]
        if e[4] != 0:
            lba = struct.unpack("<I", e[8:12])[0]
            cnt = struct.unpack("<I", e[12:16])[0]
            return lba * SECTOR, cnt * SECTOR
    raise SystemExit("no partition")


def cmd_extract(disk, part):
    off, size = disk_info(disk)
    size_mb = size // (1024 * 1024)
    if disk.endswith(".qcow2") or disk.endswith(".vmdk"):
        # qemu-img dd's skip/count semantics are error prone (count is applied
        # before skip on some builds, silently truncating the result). Convert
        # to a raw file once and slice exact bytes instead.
        raw = part + ".disk.raw"
        run(["qemu-img", "convert", "-O", "raw", disk, raw])
        with open(raw, "rb") as src, open(part, "wb") as dst:
            src.seek(off)
            remaining = size
            while remaining:
                chunk = src.read(min(1 << 20, remaining))
                if not chunk:
                    break
                dst.write(chunk)
                remaining -= len(chunk)
        os.unlink(raw)
    else:
        with open(disk, "rb") as src, open(part, "wb") as dst:
            src.seek(off)
            remaining = size
            while remaining:
                chunk = src.read(min(1 << 20, remaining))
                if not chunk:
                    break
                dst.write(chunk)
                remaining -= len(chunk)
    # The vendor image was captured with an unclean ext3 journal.  If the
    # journal is left in place, the kernel replays it on next boot and silently
    # discards any offline edits made with debugfs (debugfs bypasses the
    # journal).  Replay it now so edits persist.
    checked = subprocess.run([tool("e2fsck"), "-fy", part], env=env(),
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    # e2fsck 1/2 mean corrected errors; 4+ means unresolved corruption/failure.
    if checked.returncode not in (0, 1, 2):
        raise SystemExit("filesystem check failed; no guest edits applied:\n" +
                         checked.stdout.decode(errors="replace"))
    print(f"extracted {part} ({size_mb} MiB, journal replayed)")


def debugfs(part, request, write=False):
    """Run one debugfs request. Its exit status says nothing about the request."""
    command = [tool("debugfs"), *(["-w"] if write else []), "-R", request, part]
    done = subprocess.run(command, env=env(), stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    return done.stdout.decode(errors="replace")


def cmd_install(part, host_path, guest_path, mode):
    """Put one file into the guest filesystem and prove that it arrived.

    debugfs exits successfully even when a request fails, so the result is read
    back: the contents must match byte for byte, with the requested permissions.
    """
    permissions = int(mode, 8) & 0o7777
    if int(mode, 8) != 0o100000 | permissions:
        raise SystemExit(f"mode must describe a regular file, such as 0100644: {mode}")
    if any(character in value for value in (host_path, guest_path) for character in '"\n'):
        raise SystemExit("quotes and newlines are not supported in paths")
    if not os.path.isfile(host_path):
        raise SystemExit(f"missing file to install: {host_path}")
    debugfs(part, f'rm "{guest_path}"', write=True)  # reports harmlessly if absent
    messages = debugfs(part, f'write "{host_path}" "{guest_path}"', write=True)
    messages += debugfs(part, f'sif "{guest_path}" mode {mode}', write=True)
    found = re.search(r"Type:\s+(\S+)\s+Mode:\s+([0-7]+)", debugfs(part, f'stat "{guest_path}"'))
    with tempfile.TemporaryDirectory() as scratch:
        copy = os.path.join(scratch, "readback")
        debugfs(part, f'dump "{guest_path}" "{copy}"')
        if not found or found.group(1) != "regular":
            problem = "the file is not there"
        elif int(found.group(2), 8) != permissions:
            problem = f"permissions are {found.group(2)}"
        elif not os.path.isfile(copy) or not filecmp.cmp(host_path, copy, shallow=False):
            problem = "the contents differ"
        else:
            return
    raise SystemExit(f"guest write not verified for {guest_path}: {problem}\n{messages}")


def cmd_merge(disk, part, out=None):
    off, expected_size = disk_info(disk)
    if os.path.getsize(part) != expected_size:
        raise SystemExit("partition length changed; refusing to corrupt the disk")
    # Read-only check: a damaged filesystem must never reach a disk.
    checked = subprocess.run([tool("e2fsck"), "-fn", part], env=env(),
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if checked.returncode != 0:
        raise SystemExit("edited filesystem failed its check; the disk was not changed:\n" +
                         checked.stdout.decode(errors="replace"))
    out = out or disk
    if disk.endswith(".qcow2") or disk.endswith(".vmdk"):
        raw = out + ".raw.tmp"
        run(["qemu-img", "convert", "-O", "raw", disk, raw])
    else:
        raw = disk
    with open(raw, "r+b") as f:
        f.seek(off)
        with open(part, "rb") as p:
            shutil.copyfileobj(p, f, 1 << 20)
    if raw != out:
        generated = out + ".merge.tmp"
        try:
            run(["qemu-img", "convert", "-O", "qcow2", raw, generated])
            os.replace(generated, out)
        finally:
            if os.path.exists(generated): os.unlink(generated)
            if os.path.exists(raw): os.unlink(raw)
    print(f"merged {part} into {out}")


def cmd_dump(part, guest_path, host_path):
    with open(host_path, "wb") as out:
        subprocess.run([tool("debugfs"), "-R",
                        f'dump "{guest_path}" "{host_path}"', part],
                       check=False, env=env(), stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL)
    if os.path.getsize(host_path) == 0:
        raise SystemExit(f"dump failed: {guest_path}")


def cmd_ls(part, guest_dir):
    run([tool("debugfs"), "-R", f"ls -l {guest_dir}", part],
        stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    cmd = sys.argv[1]
    if cmd == "extract":
        cmd_extract(sys.argv[2], sys.argv[3])
    elif cmd == "merge":
        cmd_merge(sys.argv[2], sys.argv[3], sys.argv[4] if len(sys.argv) > 4 else None)
    elif cmd == "install":
        cmd_install(*sys.argv[2:6])
    elif cmd == "dump":
        cmd_dump(sys.argv[2], sys.argv[3], sys.argv[4])
    elif cmd == "ls":
        cmd_ls(sys.argv[2], sys.argv[3])
    else:
        raise SystemExit(__doc__)
