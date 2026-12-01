#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Build a webOS .ipk (GNU ar containing debian-binary, control.tar.gz,
data.tar.gz) from an application directory.

webOS `ipkg` accepts the classic Debian-style ar package.  This builds one
without the HP SDK, so the project can produce test packages on macOS.

Usage: build-ipk.py <app-dir> <out.ipk>
"""
import io
import json
import os
import sys
import tarfile
import time


def tar_gz(files):
    """files: list of (archive_name, source_path|bytes)"""
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz", format=tarfile.GNU_FORMAT) as tf:
        # ipkg needs explicit directory entries for the tree it extracts into.
        seen = set()
        for name, _src in files:
            parts = name.strip("./").split("/")[:-1]
            cur = "."
            for part in parts:
                cur = cur + "/" + part if cur != "." else "./" + part
                if cur in seen:
                    continue
                seen.add(cur)
                ti = tarfile.TarInfo(cur)
                ti.type = tarfile.DIRTYPE
                ti.mode = 0o755
                ti.mtime = int(time.time())
                ti.uid = ti.gid = 0
                ti.uname = ti.gname = "root"
                tf.addfile(ti)
        for name, src in files:
            ti = tarfile.TarInfo(name)
            ti.mtime = int(time.time())
            ti.mode = 0o644
            ti.uid = ti.gid = 0
            ti.uname = ti.gname = "root"
            if isinstance(src, bytes):
                ti.size = len(src)
                tf.addfile(ti, io.BytesIO(src))
            else:
                ti.size = os.path.getsize(src)
                with open(src, "rb") as f:
                    tf.addfile(ti, f)
    return buf.getvalue()


def ar(entries):
    """entries: list of (name, bytes) -> GNU ar archive bytes"""
    out = bytearray(b"!<arch>\n")
    for name, data in entries:
        hdr = "{:<16}{:<12}{:<6}{:<6}{:<8}{:<10}`\n".format(
            name, "0", "0", "0", "100644", str(len(data)))
        out += hdr.encode("ascii")
        out += data
        if len(data) % 2:
            out += b"\n"
    return bytes(out)


def main(app_dir, out_path):
    idx = os.path.join(app_dir, "appinfo.json")
    if not os.path.isfile(idx):
        sys.exit(f"no appinfo.json in {app_dir}")
    info = json.load(open(idx))
    app_id = info["id"]
    version = info.get("version", "1.0.0")

    control = (
        f"Package: {app_id}\n"
        f"Version: {version}\n"
        "Architecture: all\n"
        "Section: misc\n"
        "Priority: optional\n"
        "Maintainer: webOS on Apple Silicon\n"
        f"Description: {info.get('title', app_id)}\n"
    ).encode()

    data_files = []
    for root, _dirs, files in os.walk(app_dir):
        for f in files:
            full = os.path.join(root, f)
            rel = os.path.relpath(full, app_dir)
            data_files.append((f"./usr/palm/applications/{app_id}/{rel}", full))

    debian_binary = b"2.0\n"
    control_tar = tar_gz([("./control", control)])
    data_tar = tar_gz(data_files)

    pkg = ar([("debian-binary", debian_binary),
              ("control.tar.gz", control_tar),
              ("data.tar.gz", data_tar)])
    with open(out_path, "wb") as f:
        f.write(pkg)
    print(f"wrote {out_path} ({len(pkg)} bytes, {len(data_files)} files, id {app_id})")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
