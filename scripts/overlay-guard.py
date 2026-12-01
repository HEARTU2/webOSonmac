#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Validate and atomically install a generated disk without losing old devices."""
import argparse
import fcntl
import os
from pathlib import Path
import shutil
import subprocess
import time
import uuid


def validate(base, dest, rebuild=False):
    base, dest = Path(base), Path(dest)
    if not base.is_file() or base.resolve() == dest.resolve():
        raise ValueError("output must be a compatibility copy, never the pristine base")
    if dest.is_symlink():
        raise ValueError("refusing to replace a symlink destination")
    if dest.exists():
        if not rebuild:
            raise ValueError("existing device preserved. Use a NEW output path to build an updated "
                             "compatibility image. Explicit --rebuild-existing creates a unique "
                             "recovery copy before replacing the selected device.")
        lsof = shutil.which("lsof")
        if not lsof:
            raise ValueError("lsof is required to verify that the destination is not in use")
        result = subprocess.run([lsof, "-t", "--", str(dest)], capture_output=True, text=True)
        if result.returncode not in (0, 1) or result.stdout.strip():
            raise ValueError("destination is open by a process; stop that device before rebuilding")


def install(base, dest, generated, rebuild=False):
    dest, generated = Path(dest), Path(generated)
    # Serialise builders; the VM also refuses a locked/in-use image. No lock file
    # is interpreted as a PID, and no process is killed by this utility.
    lock = dest.with_name(dest.name + ".build.lock")
    with lock.open("a") as handle:
        os.chmod(lock, 0o600)
        fcntl.flock(handle, fcntl.LOCK_EX)
        validate(base, dest, rebuild)
        if dest.exists():
            recovery = dest.with_name(dest.name + ".recovery-" +
                                      time.strftime("%Y%m%d-%H%M%S") + "-" + uuid.uuid4().hex)
            shutil.copy2(dest, recovery)
            os.chmod(recovery, 0o600)
            print(f"preserved complete previous device, apps and snapshots: {recovery}")
        os.chmod(generated, 0o600)
        os.replace(generated, dest)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("base")
    ap.add_argument("destination")
    ap.add_argument("rebuild", nargs="?", default="")
    ap.add_argument("--install", metavar="GENERATED")
    # The shell passes the literal flag as a value after '--'.
    args = ap.parse_args()
    try:
        rebuild = args.rebuild == "rebuild-existing"
        if args.rebuild and not rebuild:
            raise ValueError("expected --rebuild-existing as the optional second shell argument")
        if args.install:
            install(args.base, args.destination, args.install, rebuild)
        else:
            validate(args.base, args.destination, rebuild)
    except (ValueError, OSError) as error:
        raise SystemExit(f"overlay build refused: {error}")
