#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Minimal QMP client for QEMU: screendump and HMP commands over a unix socket."""
import json, socket, sys, time, os

def qmp(sock_path, commands, timeout=10):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    s.connect(sock_path)
    f = s.makefile("rwb")
    def read():
        line = f.readline()
        if not line:
            raise RuntimeError("QMP closed")
        return json.loads(line)
    read()  # greeting
    f.write(json.dumps({"execute": "qmp_capabilities"}).encode() + b"\n"); f.flush()
    read()
    results = []
    for cmd in commands:
        if isinstance(cmd, str):
            cmd = {"execute": cmd}
        f.write(json.dumps(cmd).encode() + b"\n"); f.flush()
        while True:
            msg = read()
            if "return" in msg or "error" in msg:
                results.append(msg)
                break
    s.close()
    return results

if __name__ == "__main__":
    sock = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else "screen.ppm"
    cmds = [{"execute": "screendump", "arguments": {"filename": os.path.abspath(out)}}]
    std = os.path.abspath(out).replace(".ppm", ".std.txt")
    cmds.append({"execute": "human-monitor-command", "arguments": {"command-line": f"screendump {std}"}})
    r = qmp(sock, cmds)
    print(json.dumps(r, indent=1))
