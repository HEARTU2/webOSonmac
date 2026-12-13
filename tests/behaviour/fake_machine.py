#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Stand-in for qemu-system-i386 that records what the app asks of it. No VM runs.

It answers the control, display, touch and developer-shell channels well enough for
the app to believe a guest booted, and appends what it receives to files in the
folder named by TRACE_DIR, one file per channel so that ordering within a channel
is meaningful.
"""
import fcntl
import json
import os
import re
import signal
import socket
import struct
import sys
import threading

ARGS = sys.argv[1:]
# The app gives its machine no setting it was not told to pass, so the folder is
# named in a file beside this program rather than in the environment.
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "trace-dir")) as _named:
    TRACE = _named.read().strip()
SCREENS = {"webos-1.4.5": (320, 480), "webos-2.2.4": (480, 800), "webos-3.0.5": (1024, 768)}


def record(channel, line):
    with open(os.path.join(TRACE, channel), "a") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        handle.write(line + "\n")


def value(option):
    return ARGS[ARGS.index(option) + 1] if option in ARGS else ""


def exact(connection, count):
    data = b""
    while len(data) < count:
        chunk = connection.recv(count - len(data))
        if not chunk:
            raise EOFError
        data += chunk
    return data


def listen(address, handler):
    server = socket.socket(socket.AF_UNIX)
    server.bind(address)
    server.listen(8)

    def accept():
        while True:
            connection, _ = server.accept()
            threading.Thread(target=guarded, args=(handler, connection), daemon=True).start()
    threading.Thread(target=accept, daemon=True).start()


def guarded(handler, connection):
    try:
        with connection:
            handler(connection)
    except (EOFError, OSError):
        pass


def saved_snapshots():
    drive = value("-drive")  # the first -drive is the writable disk
    return drive.split(",")[0][len("file="):] + ".fake-snapshots"


def control(connection):
    stream = connection.makefile("rwb", buffering=0)
    stream.write(b'{"QMP": {}}\n')
    for line in stream:
        request = json.loads(line)
        name, arguments = request["execute"], request.get("arguments", {})
        if name != "query-blockstats":  # polled while the guest saves, so its count varies
            record("control", json.dumps({"execute": name, "arguments": arguments}, sort_keys=True))
        result = {}
        if name == "query-blockstats":
            result = [{"device": "ide0-hd0", "stats": {"wr_bytes": 4096}}]
        if name == "human-monitor-command":
            words = arguments["command-line"].split()
            result = ""
            if words[0] == "savevm":
                with open(saved_snapshots(), "a") as handle:
                    handle.write(words[1] + "\n")
            elif words == ["info", "snapshots"]:
                names = open(saved_snapshots()).read().split() if os.path.exists(saved_snapshots()) else []
                result = "".join(f"--   {n}   1 MiB\n" for n in names)
        stream.write(json.dumps({"return": result}).encode() + b"\n")
        if name == "quit":
            os._exit(0)


def display(connection):
    width, height = SCREENS[value("-name")]
    connection.sendall(b"RFB 003.008\n")
    exact(connection, 12)
    connection.sendall(b"\1\1")
    exact(connection, 1)
    connection.sendall(b"\0\0\0\0")
    exact(connection, 1)
    pixel_format = struct.pack(">BBBBHHHBBBBBB", 32, 24, 0, 1, 255, 255, 255, 16, 8, 0, 0, 0, 0)
    connection.sendall(struct.pack(">HH", width, height) + pixel_format + struct.pack(">I", 4) + b"fake")
    exact(connection, 20)  # set pixel format
    exact(connection, 16)  # set encodings
    painted = False
    while True:
        exact(connection, 10)  # update request
        if not painted:
            painted = True
            connection.sendall(struct.pack(">BBHHHHHi", 0, 0, 1, 0, 0, width, height, 0)
                               + bytes((60, 120, 180, 0)) * (width * height))


def touch(connection):
    width, height = SCREENS[value("-name")]
    while True:
        magic, kind, count = struct.unpack("<IHH", exact(connection, 8))
        if kind == 2:
            record("touch", "hello")
            connection.sendall(struct.pack("<IiIIII", 0x31525457, 0, 1, width, height, 1))
        elif kind == 4:
            connection.sendall(struct.pack("<IiI", 0x31525457, 0, 0))
        elif kind == 1:
            for _ in range(count):
                _, event, x, y, _ = struct.unpack("<IHhhH", exact(connection, 12))
                record("touch", f"event {event} {x} {y}")
            connection.sendall(struct.pack("<Ii", 0x31525457, 0))


def shell(connection):
    received = b""
    while True:
        chunk = connection.recv(4096)
        if not chunk:
            return
        received += chunk
        marker = re.search(rb"printf '\n(__WEBOS_DONE_\d+__):%d\n' \$\?\n", received)
        if marker:
            command = received[:marker.start()].decode().strip()
            if command != "echo __ready__":  # polled until ready, so its count varies
                record("shell", command)
            connection.sendall(b"stand-in output\n" + marker.group(1) + b":0\n")
            return


def main():
    signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
    held = fcntl.fcntl(0, 50, bytes(1024)).split(b"\0")[0].decode()  # F_GETPATH
    record("launch", json.dumps({
        "arguments": ARGS,
        "stdin": os.path.basename(held),
        "environment": {key: os.environ.get(key, "") for key in ("PYTHONUNBUFFERED", "QEMU_VGABIOS")},
    }, sort_keys=True))
    qmp = value("-qmp").split(",")[0][len("unix:"):]
    vnc = value("-vnc")[len("unix:"):]
    with open(value("-pidfile"), "w") as handle:
        handle.write(f"{os.getpid()}\n")
    for path in (qmp, vnc):
        if os.path.exists(path):
            os.unlink(path)
    listen(vnc, display)
    listen(qmp, control)
    # Only the private sockets are served. A host TCP forward reaches nothing here,
    # so a launcher that used one for touch or the shell would never become ready.
    handlers = {"2324": touch, "2323": shell}
    for path, port in re.findall(r"hostfwd=unix:([^,]+?)-:(\d+)", value("-netdev")):
        listen(path, handlers[port])  # like QEMU, fails if the socket already exists
    while True:
        signal.pause()


if __name__ == "__main__":
    main()
