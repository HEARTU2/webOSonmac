#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Join the recorded channels and replace values that differ from run to run.

usage: normalize.py WORK_DIR
"""
import os
import re
import sys

work = os.path.realpath(sys.argv[1])
spellings = sorted({sys.argv[1], work, work.replace("/private/tmp/", "/tmp/")}, key=len, reverse=True)
ids = {}


def numbered(match):
    return ids.setdefault(match.group(0).lower(), f"<id{len(ids) + 1}>")


RULES = [
    (r"(?:/private)?/tmp/classic-webos-\d+/[0-9a-f]{16}", "<ipc>"),
    (r"(10\.0\.2\.100/)[0-9A-F-]{36}", r"\1<token>"),
    (r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}", numbered),
    (r"\bpid \d+", "pid <n>"),
    (r"\bPID \d+", "PID <n>"),
    (r"\(\d+\.\d+ s\)", "(<t>)"),
    (r"\b[0-9a-f]{64}\b", "<sha>"),
    (r'("disk_(?:inode|volume)" : )"\d+"', r'\1"<n>"'),
    (r"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d \+\d{4}", "<date>"),
    (r'("QEMU_VGABIOS": )"[^"]+"', r'\1"<firmware>"'),
    (r'("-L", )"[^"]+"', r'\1"<firmware>"'),
    (r"(?:/opt/homebrew|/usr/local)/[^\s\",]*share/qemu", "<firmware>"),
]



def sort_forwards(line):
    """The app takes port forwards from an unordered map; their order has no effect."""
    return re.sub(r"(?:,hostfwd=tcp:[0-9.:]+-:\d+)+",
                  lambda m: "".join(",hostfwd=" + f for f in sorted(m.group(0).split(",hostfwd=")[1:])), line)


for channel in ["library", "delegate", "launch", "control", "touch", "shell"]:
    print(f"==== {channel}")
    path = os.path.join(work, "trace", channel)
    if not os.path.exists(path):
        continue
    for line in open(path).read().splitlines():
        for spelling in spellings:
            line = line.replace(spelling, "<work>").replace(spelling.replace("/", "\\/"), "<work>")
        line = sort_forwards(line)
        for pattern, replacement in RULES:
            line = re.sub(pattern, replacement, line)
        print(line)
