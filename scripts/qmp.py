#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Send raw QMP commands to a running webOS emulator (developer helper).

Usage:
  scripts/qmp.py <qmp-socket> '<json command>' [more json commands...]

Examples:
  scripts/qmp.py /tmp/classic-webos-$(id -u)/*/webos224.qmp '{"execute":"query-status"}'
  scripts/qmp.py /tmp/classic-webos-$(id -u)/*/webos224.qmp \
    '{"execute":"input-send-event","arguments":{"events":[{"type":"rel","data":{"axis":"x","value":50}}]}}'
"""
import json
import socket
import sys


def main():
    path, cmds = sys.argv[1], sys.argv[2:]
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(15)
    s.connect(path)
    f = s.makefile("rwb")

    def read():
        return json.loads(f.readline())

    read()  # greeting
    f.write(b'{"execute":"qmp_capabilities"}\n'); f.flush(); read()
    for c in cmds:
        msg = json.loads(c)
        f.write(json.dumps(msg).encode() + b"\n"); f.flush()
        while True:
            r = read()
            if "return" in r or "error" in r:
                print(json.dumps(r))
                break
    s.close()


if __name__ == "__main__":
    main()
