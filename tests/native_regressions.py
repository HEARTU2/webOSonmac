#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Executable protocol tests using fake peers. Never touches guest disks.

The key-name check starts an empty, paused QEMU (no disk, no network) if QEMU is
installed, and is skipped otherwise.
"""
import http.client
import json
import os
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time

binary = sys.argv[1]

def exact(c, n):
    out = b""
    while len(out) < n:
        chunk = c.recv(n - len(out))
        if not chunk:
            raise EOFError()
        out += chunk
    return out

def run(mode, peer=None, unix=False):
    if peer is None:
        subprocess.run([binary, mode], check=True, timeout=10)
        return
    with tempfile.TemporaryDirectory(prefix="wos-native-") as tmp:
        listener = socket.socket(socket.AF_UNIX if unix else socket.AF_INET)
        target = os.path.join(tmp, "s") if unix else ("127.0.0.1", 0)
        listener.bind(target)
        listener.listen()
        endpoint = target if unix else str(listener.getsockname()[1])
        failures = []
        def serve():
            try:
                with listener.accept()[0] as c:
                    c.settimeout(3)
                    peer(c)
            except Exception as exc:
                failures.append(exc)
        thread = threading.Thread(target=serve, daemon=True)
        thread.start()
        subprocess.run([binary, mode, endpoint], check=True, timeout=10)
        thread.join(4)
        listener.close()
        assert not thread.is_alive(), "peer hung"
        assert not failures, failures

def touch(c):
    assert exact(c, 8) == struct.pack("<IHH", 0x31435457, 2, 0)
    c.sendall(struct.pack("<IiIIII", 0x31525457, 0, 1, 320, 480, 1))
    assert exact(c, 8) == struct.pack("<IHH", 0x31435457, 1, 1)
    event = struct.unpack("<IHhhH", exact(c, 12))
    assert event == (0, 1, 319, 0, 0), event
    c.sendall(struct.pack("<Ii", 0x31525457, 0))
    c.shutdown(socket.SHUT_RDWR)

def touch_ping(c):
    assert exact(c, 8) == struct.pack("<IHH", 0x31435457, 2, 0)
    c.sendall(struct.pack("<IiIIII", 0x31525457, 0, 1, 320, 480, 1))
    assert exact(c, 8) == struct.pack("<IHH", 0x31435457, 4, 0)
    c.sendall(struct.pack("<IiI", 0x31525457, 0, 0))
    c.shutdown(socket.SHUT_RDWR)

def qmp(error):
    def peer(c):
        f = c.makefile("rwb", buffering=0)
        f.write(b'{"QMP": {}}\n')
        assert json.loads(f.readline())["execute"] == "qmp_capabilities"
        f.write(b'{"return": {}}\n')
        assert json.loads(f.readline())["execute"] == "human-monitor-command"
        f.write(json.dumps(error).encode() + b"\n")
    return peer

def rfb(rect=False):
    def peer(c):
        c.sendall(b"RFB 003.008\n")
        assert exact(c, 12) == b"RFB 003.008\n"
        c.sendall(b"\1\1")
        assert exact(c, 1) == b"\1"
        c.sendall(b"\0\0\0\0")
        exact(c, 1)
        w, h = (320, 480) if rect else (65535, 65535)
        pf = struct.pack(">BBBBHHHBBBBBB", 32, 24, 0, 1, 255, 255, 255, 16, 8, 0, 0, 0, 0)
        c.sendall(struct.pack(">HH", w, h) + pf + struct.pack(">I", 4) + b"test")
        if rect:
            exact(c, 20)
            exact(c, 16)
            exact(c, 10)
            c.sendall(struct.pack(">BBHHHHHi", 0, 0, 1, 319, 0, 5, 1, 0))
    return peer

def keymap():
    """The app's key names must be ones QEMU accepts; send-key errors are ignored."""
    result = subprocess.run([binary, "keymap"], capture_output=True, text=True, timeout=20)
    listed = [line for line in result.stdout.splitlines() if line.startswith("QCODES ")]
    assert listed, result.stderr[-500:]
    names = listed[0].split()[1:]
    qemu = shutil.which("qemu-system-i386") or "/opt/homebrew/bin/qemu-system-i386"
    if not os.access(qemu, os.X_OK):
        print("SKIP key names against QEMU: qemu-system-i386 not found")
    else:
        requests = [{"execute": "qmp_capabilities"}]
        requests += [{"execute": "send-key", "id": name,
                      "arguments": {"keys": [{"type": "qcode", "data": name}]}} for name in names]
        requests.append({"execute": "quit"})
        output = subprocess.run(
            [qemu, "-nodefaults", "-display", "none", "-nic", "none", "-S", "-qmp", "stdio"],
            input="".join(json.dumps(r) + "\n" for r in requests),
            capture_output=True, text=True, timeout=20, check=True).stdout
        replies = {r["id"]: r for r in map(json.loads, output.splitlines()) if "id" in r}
        assert set(replies) == set(names), "QEMU did not answer every key name"
        rejected = sorted(name for name, reply in replies.items() if "error" in reply)
        assert not rejected, f"QEMU rejects key names: {rejected}"
        print(f"PASS QEMU accepts all {len(names)} mapped key names")
    assert result.returncode == 0, result.stderr[-500:]
    print("PASS keymap")

def flush(settles):
    """A guest that writes for 0.6 s after each key combination, or never stops."""
    def peer(c):
        stream = c.makefile("rwb", buffering=0)
        stream.write(b'{"QMP": {}}\n')
        sent, started, changed, written = [], None, None, 0
        for line in iter(stream.readline, b""):
            request = json.loads(line)
            reply = {}
            if request["execute"] == "send-key":
                if sent and settles:
                    assert time.monotonic() - changed >= 0.35, "next step sent while still writing"
                sent.append([key["data"] for key in request["arguments"]["keys"]])
                started = changed = time.monotonic()
            elif request["execute"] == "query-blockstats":
                if started and (not settles or time.monotonic() - started < 0.6):
                    written += 4096
                    changed = time.monotonic()
                reply = [{"device": "ide0-hd0", "stats": {"wr_bytes": written}}]
            stream.write(json.dumps({"return": reply}).encode() + b"\n")
        assert sent == [["alt", "sysrq", "s"], ["alt", "sysrq", "u"]], sent
    return peer

run("ipc")
run("ipc-system-base")
run("execution-lock")
run("geometry")
run("scroll")
keymap()
run("touch-disconnect", touch, unix=True)
run("touch-ping", touch_ping, unix=True)
run("qmp-error", qmp({"error": {"class": "GenericError", "desc": "snapshot rejected"}}), unix=True)
run("qmp-error", qmp({"return": "Device does not support snapshots"}), unix=True)
run("flush-settles", flush(True), unix=True)
run("flush-busy", flush(False), unix=True)
run("rfb-size", rfb())
run("rfb-rect", rfb(True))
with tempfile.TemporaryDirectory(prefix="wos-package-") as tmp:
    package = os.path.join(tmp, "sample.ipk")
    with open(package, "wb") as f:
        f.write(b"test-package-content")
    with open(os.path.join(tmp, "private.txt"), "wb") as f:
        f.write(b"not authorized")
    address = os.path.join(tmp, "p")
    proc = subprocess.Popen([binary, "http", package, address], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        token = proc.stdout.readline().strip()
        assert os.stat(address).st_mode & 0o777 == 0o600, oct(os.stat(address).st_mode)
        for path, status in [("/", 404), ("/private.txt", 404), (f"/{token}/../private.txt", 404), (f"/{token}/package.ipk", 200)]:
            c = http.client.HTTPConnection("guest", timeout=3)
            c.sock = socket.socket(socket.AF_UNIX)
            c.sock.settimeout(3)
            c.sock.connect(address)
            c.request("GET", path)
            response = c.getresponse()
            body = response.read()
            assert response.status == status, (path, response.status)
            assert body == (b"test-package-content" if status == 200 else b"")
            c.close()
        proc.communicate("done\n", timeout=5)
        assert proc.returncode == 0
        assert not os.path.exists(address), "package socket left behind"
        print("PASS tokenized package transfer; sibling and traversal requests denied")
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
print("Native protocol/geometry regressions passed (mock peers; no VM)")
