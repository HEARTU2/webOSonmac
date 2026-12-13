# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Image downloader tests. A loopback server only: no real host is ever contacted
and no real image is written. Data roots are temporary folders."""
import contextlib
import hashlib
import http.server
import importlib.util
import io
import json
import os
import signal
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest import mock
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("image_download", ROOT / "scripts/image_download.py")
dl = importlib.util.module_from_spec(SPEC)
sys.modules["image_download"] = dl
SPEC.loader.exec_module(dl)

BODY = bytes(range(256)) * 400  # 102,400 bytes
SHA = hashlib.sha256(BODY).hexdigest()
PLENTY = lambda folder: 10 ** 12


class Server:
    """Plain HTTP on 127.0.0.1. `behave(handler, number)` answers each request."""

    def __init__(self, behave):
        self.requests = []
        outer = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.0"

            def log_message(self, *args):
                pass

            def do_GET(self):
                outer.requests.append({"path": self.path, "headers": dict(self.headers),
                                       "raw": [k for k in self.headers.keys()]})
                behave(self, len(outer.requests))

        self.httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.httpd.daemon_threads = True
        self.httpd.block_on_close = False
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()
        self.url = f"http://127.0.0.1:{self.httpd.server_address[1]}/image"

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.thread.join(5)


def serve_body(handler, body=BODY, status=200, ctype="application/octet-stream"):
    """Answer like a normal file server, honouring Range."""
    rng = handler.headers.get("Range")
    if rng and rng.startswith("bytes="):
        start = int(rng[6:].split("-")[0])
        part = body[start:]
        handler.send_response(206)
        handler.send_header("Content-Range", f"bytes {start}-{len(body) - 1}/{len(body)}")
    else:
        part = body
        handler.send_response(status)
    handler.send_header("Content-Type", ctype)
    handler.send_header("Content-Length", str(len(part)))
    handler.end_headers()
    handler.wfile.write(part)


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="webos image test ")  # a path with spaces
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.servers = []
        self.events = []
        self.waits = []

    def tearDown(self):
        for server in self.servers:
            server.close()

    def serve(self, behave):
        server = Server(behave)
        self.servers.append(server)
        return server

    def item(self, url, have=0):
        path = dl.original_dir(self.root) / "image.zip"
        return dl.Item("9.9", url, "127.0.0.1", len(BODY), SHA, path, have)

    def fetch(self, item, **kw):
        kw.setdefault("sleep", self.waits.append)
        kw.setdefault("disk_free", PLENTY)
        return dl.fetch(item, self.events.append, allow_loopback_http=True, **kw)

    def partial(self, item):
        return Path(str(item.path) + ".partial")

    def kinds(self):
        return [e["event"] for e in self.events]


class FetchTests(Base):
    def test_full_fetch(self):
        server = self.serve(lambda h, n: serve_body(h))
        item = self.item(server.url)
        path = self.fetch(item)
        self.assertEqual(path.read_bytes(), BODY)
        self.assertFalse(self.partial(item).exists())
        progress = [e for e in self.events if e["event"] == "progress"]
        self.assertEqual(progress[-1]["bytes"], len(BODY))
        self.assertEqual(progress[-1]["total"], len(BODY))
        self.assertEqual(progress[-1]["version"], "9.9")

    def test_resume_sends_range_and_matches(self):
        server = self.serve(lambda h, n: serve_body(h))
        item = self.item(server.url)
        item.path.parent.mkdir(parents=True)
        self.partial(item).write_bytes(BODY[:30000])
        self.assertEqual(self.fetch(item).read_bytes(), BODY)
        self.assertEqual(server.requests[0]["headers"]["Range"], "bytes=30000-")

    def test_server_ignoring_range_restarts(self):
        def ignore(h, n):
            h.send_response(200)
            h.send_header("Content-Length", str(len(BODY)))
            h.end_headers()
            h.wfile.write(BODY)
        server = self.serve(ignore)
        item = self.item(server.url)
        item.path.parent.mkdir(parents=True)
        self.partial(item).write_bytes(BODY[:30000])
        self.assertEqual(self.fetch(item).read_bytes(), BODY)

    def test_range_survives_a_local_redirect(self):
        def behave(h, n):
            if h.path == "/image":
                h.send_response(302)
                h.send_header("Location", "/real")
                h.send_header("Content-Length", "0")
                h.end_headers()
            else:
                serve_body(h)
        server = self.serve(behave)
        item = self.item(server.url)
        item.path.parent.mkdir(parents=True)
        self.partial(item).write_bytes(BODY[:1000])
        self.assertEqual(self.fetch(item).read_bytes(), BODY)
        self.assertEqual([r["path"] for r in server.requests], ["/image", "/real"])
        self.assertEqual(server.requests[1]["headers"]["Range"], "bytes=1000-")

    def test_a_redirect_closes_the_connection_it_came_over(self):
        # A server that keeps the connection open although "Connection: close" was asked for.
        made = []

        class Tracked(dl.http.client.HTTPConnection):
            def __init__(self, *args, **kwargs):
                super().__init__(*args, **kwargs)
                made.append(self)

        def behave(h, n):
            if h.path == "/image":
                h.send_response(302)
                h.send_header("Location", "/real")
                h.send_header("Content-Length", "0")
                h.send_header("Connection", "keep-alive")
                h.end_headers()
            else:
                serve_body(h)
        server = self.serve(behave)
        with mock.patch.object(dl.http.client, "HTTPConnection", Tracked):
            response = dl._open(server.url, 0, True, None)
            redirected = made[0]
            still_open = redirected.sock is not None
            response.close()
        self.assertEqual(len(made), 2)
        self.assertFalse(still_open)

    def test_redirect_to_a_non_https_address_is_refused(self):
        def behave(h, n):
            h.send_response(302)
            h.send_header("Location", "http://example.invalid/x")
            h.send_header("Content-Length", "0")
            h.end_headers()
        item = self.item(self.serve(behave).url)
        with self.assertRaises(dl.DownloadError) as caught:
            self.fetch(item)
        self.assertEqual(caught.exception.code, "insecure")

    def test_bad_port_or_malformed_redirect_target_is_a_clean_error(self):
        for target in ("http://127.0.0.1:abc/x", "http://[::1/x", "http://127.0.0.1:99999/x"):
            def behave(h, n, target=target):
                h.send_response(302)
                h.send_header("Location", target)
                h.send_header("Content-Length", "0")
                h.end_headers()
            item = self.item(self.serve(behave).url)
            with self.assertRaises(dl.DownloadError) as caught:
                self.fetch(item)
            self.assertIn(caught.exception.code, ("unavailable", "insecure"), target)
            self.assertFalse(item.path.exists())

    def test_low_space_leaves_an_existing_file_in_place(self):
        server = self.serve(lambda h, n: serve_body(h))
        item = self.item(server.url)
        item.path.parent.mkdir(parents=True)
        item.path.write_bytes(b"users file")
        with self.assertRaises(dl.DownloadError) as caught:
            self.fetch(item, disk_free=lambda folder: 0)
        self.assertEqual(caught.exception.code, "space")
        self.assertEqual(item.path.read_bytes(), b"users file")
        self.assertEqual([p.name for p in item.path.parent.iterdir() if ".rejected-" in p.name], [])
        bad = self.item("ftp://x/y")
        with self.assertRaises(dl.DownloadError):
            self.fetch(bad)
        self.assertEqual(item.path.read_bytes(), b"users file")

    def test_a_full_disk_while_writing_is_reported_as_space(self):
        import errno
        from unittest import mock
        server = self.serve(lambda h, n: serve_body(h))
        item = self.item(server.url)
        with mock.patch.object(dl.os, "write", side_effect=OSError(errno.ENOSPC, "No space left")):
            with self.assertRaises(dl.DownloadError) as caught:
                self.fetch(item)
        self.assertEqual(caught.exception.code, "space")
        out = io.StringIO()
        config = self.root / "v.json"
        config.write_text(json.dumps({"versions": {"9.9": {
            "ova_url": server.url, "ova_filename": "image.zip", "ova_sha256": SHA,
            "ova_size": len(BODY), "boot_iso": "b"}}}))
        with mock.patch.object(dl.os, "write", side_effect=OSError(errno.EDQUOT, "Quota")), \
                contextlib.redirect_stdout(out):
            code = dl.main(["fetch", "9.9", "--root", str(self.root / "cli"), "--config", str(config)],
                           allow_loopback_http=True, disk_free=PLENTY)
        self.assertEqual(code, 1)
        self.assertEqual(json.loads(out.getvalue().splitlines()[-1])["code"], "space")

    def test_unexpected_failures_and_interrupts_end_in_an_error_event(self):
        from unittest import mock
        config = self.root / "u.json"
        config.write_text(json.dumps({"versions": {"9.9": {
            "ova_url": "https://example.test/x", "ova_filename": "image.zip", "ova_sha256": SHA,
            "ova_size": len(BODY), "boot_iso": "b"}}}))
        config = str(config)
        for boom, expected in ((ValueError("odd"), 1), (RuntimeError("odd"), 1),
                               (KeyboardInterrupt(), 130)):
            out = io.StringIO()
            with mock.patch.object(dl, "fetch", side_effect=boom), contextlib.redirect_stdout(out):
                code = dl.main(["fetch", "9.9", "--root", str(self.root), "--config", config])
            self.assertEqual(code, expected)
            last = json.loads(out.getvalue().splitlines()[-1])
            self.assertEqual(last["event"], "error")
            self.assertNotIn("Traceback", last["message"])

    def test_web_page_instead_of_the_image_installs_nothing(self):
        page = b"<html>please sign in</html>"
        for ctype in ("text/html; charset=utf-8", "application/octet-stream"):
            def behave(h, n, ctype=ctype):
                h.send_response(200)
                h.send_header("Content-Type", ctype)
                h.send_header("Content-Length", str(len(page)))
                h.end_headers()
                h.wfile.write(page)
            server = self.serve(behave)
            item = self.item(server.url)
            with self.assertRaises(dl.DownloadError) as caught:
                self.fetch(item)
            self.assertIn(caught.exception.code, ("mismatch", "too_large"))
            self.assertIn("Import", str(caught.exception))
            self.assertFalse(item.path.exists())
            self.assertEqual(len(server.requests), 1)  # not retried
            self.assertEqual(self.waits, [])

    def test_oversized_page_is_too_large_and_nothing_is_installed(self):
        big = b"x" * (len(BODY) + 5000)
        server = self.serve(lambda h, n: serve_body(h, big))
        item = self.item(server.url)
        with self.assertRaises(dl.DownloadError) as caught:
            self.fetch(item)
        self.assertEqual(caught.exception.code, "too_large")
        self.assertFalse(item.path.exists())

    def test_rate_limit_and_404_are_unavailable_with_one_request(self):
        for status in (404, 429, 403):
            def behave(h, n, status=status):
                h.send_response(status)
                h.send_header("Content-Length", "0")
                h.end_headers()
            server = self.serve(behave)
            item = self.item(server.url)
            with self.assertRaises(dl.DownloadError) as caught:
                self.fetch(item)
            self.assertEqual(caught.exception.code, "unavailable")
            self.assertIn("Import", str(caught.exception))
            self.assertEqual(len(server.requests), 1)
            self.assertFalse(item.path.exists())

    def test_500_then_200_retries_once(self):
        def behave(h, n):
            if n == 1:
                h.send_response(500)
                h.send_header("Content-Length", "0")
                h.end_headers()
            else:
                serve_body(h)
        item = self.item(self.serve(behave).url)
        self.fetch(item)
        self.assertEqual(item.path.read_bytes(), BODY)
        self.assertEqual(self.kinds().count("retry"), 1)
        self.assertEqual([e["attempt"] for e in self.events if e["event"] == "retry"], [2])
        self.assertEqual(self.waits, [2])

    def test_gives_up_after_the_attempts_and_keeps_progress(self):
        def behave(h, n):
            h.send_response(503)
            h.send_header("Content-Length", "0")
            h.end_headers()
        item = self.item(self.serve(behave).url)
        with self.assertRaises(dl.DownloadError) as caught:
            self.fetch(item)
        self.assertEqual(caught.exception.code, "network")
        self.assertEqual(self.waits, [2, 4])
        self.assertFalse(item.path.exists())

    def test_dropped_connection_resumes_on_retry(self):
        def behave(h, n):
            if n == 1:
                h.send_response(200)
                h.send_header("Content-Length", str(len(BODY)))
                h.end_headers()
                h.wfile.write(BODY[:40000])
                h.wfile.flush()
                h.connection.close()
            else:
                serve_body(h)
        server = self.serve(behave)
        item = self.item(server.url)
        self.fetch(item)
        self.assertEqual(item.path.read_bytes(), BODY)
        self.assertEqual(server.requests[1]["headers"]["Range"], "bytes=40000-")

    def test_body_never_exceeds_the_expected_size(self):
        def behave(h, n):  # no Content-Length: a stream that never ends
            h.send_response(200)
            h.end_headers()
            try:
                for _ in range(200):
                    h.wfile.write(b"z" * 10000)
            except OSError:
                pass
        item = self.item(self.serve(behave).url)
        with self.assertRaises(dl.DownloadError) as caught:
            self.fetch(item)
        self.assertEqual(caught.exception.code, "mismatch")
        self.assertFalse(item.path.exists())
        self.assertFalse(self.partial(item).exists())
        # nothing larger than the image was ever written
        self.assertLessEqual(max([0] + [e["bytes"] for e in self.events if e["event"] == "progress"]),
                             len(BODY))

    def test_longer_partial_is_discarded(self):
        server = self.serve(lambda h, n: serve_body(h))
        item = self.item(server.url)
        item.path.parent.mkdir(parents=True)
        self.partial(item).write_bytes(b"q" * (len(BODY) + 10))
        self.assertEqual(self.fetch(item).read_bytes(), BODY)
        self.assertNotIn("Range", server.requests[0]["headers"])

    def test_mismatch_is_discarded_and_not_retried(self):
        wrong = bytes(reversed(BODY))
        server = self.serve(lambda h, n: serve_body(h, wrong))
        item = self.item(server.url)
        with self.assertRaises(dl.DownloadError) as caught:
            self.fetch(item)
        self.assertEqual(caught.exception.code, "mismatch")
        self.assertEqual(len(server.requests), 1)
        self.assertFalse(item.path.exists())
        self.assertFalse(self.partial(item).exists())

    def test_non_https_is_refused_without_the_test_switch(self):
        server = self.serve(lambda h, n: serve_body(h))
        item = self.item(server.url)
        with self.assertRaises(dl.DownloadError) as caught:
            dl.fetch(item, self.events.append, disk_free=PLENTY)
        self.assertEqual(caught.exception.code, "insecure")
        self.assertEqual(server.requests, [])
        for bad in ("ftp://x/y", "file:///etc/passwd", "http://example.com/x", "/relative"):
            with self.assertRaises(dl.DownloadError):
                dl.fetch(self.item(bad), self.events.append, allow_loopback_http=True,
                         disk_free=PLENTY)

    def test_the_test_switch_is_not_reachable_from_outside(self):
        text = (ROOT / "scripts/image_download.py").read_text()
        self.assertNotRegex(text, r"os\.environ|getenv")
        self.assertNotIn("--allow", text)

    def test_low_space_makes_no_request(self):
        server = self.serve(lambda h, n: serve_body(h))
        item = self.item(server.url)
        with self.assertRaises(dl.DownloadError) as caught:
            self.fetch(item, disk_free=lambda folder: len(BODY) + dl.MARGIN - 1)
        self.assertEqual(caught.exception.code, "space")
        self.assertEqual(server.requests, [])
        self.assertFalse(self.partial(item).exists() and self.partial(item).stat().st_size)
        # remaining bytes count, not the whole size, when resuming
        item.path.parent.mkdir(parents=True, exist_ok=True)
        self.partial(item).write_bytes(BODY[:50000])
        self.fetch(item, disk_free=lambda folder: (len(BODY) - 50000) + dl.MARGIN)

    def test_request_headers_carry_only_the_allowed_names(self):
        server = self.serve(lambda h, n: serve_body(h))
        item = self.item(server.url)
        item.path.parent.mkdir(parents=True)
        self.partial(item).write_bytes(BODY[:10])
        self.fetch(item)
        request = server.requests[0]
        self.assertEqual(sorted(k.lower() for k in request["raw"]),
                         ["accept", "connection", "host", "range", "user-agent"])
        self.assertEqual(request["headers"]["User-Agent"], "webOSonmac")

    def test_a_good_existing_file_is_reused_and_a_bad_one_is_set_aside(self):
        server = self.serve(lambda h, n: serve_body(h))
        item = self.item(server.url)
        item.path.parent.mkdir(parents=True)
        item.path.write_bytes(BODY)
        self.fetch(item)
        self.assertEqual(server.requests, [])
        item.path.write_bytes(b"not it")
        self.fetch(item)
        self.assertEqual(item.path.read_bytes(), BODY)
        aside = [p for p in item.path.parent.iterdir() if ".rejected-" in p.name]
        self.assertEqual([p.read_bytes() for p in aside], [b"not it"])

    def test_cancel_keeps_a_resumable_partial(self):
        class Stop(Exception):
            pass

        def behave(h, n):
            serve_body(h)

        server = self.serve(behave)
        item = self.item(server.url)
        calls = []

        def report(event):
            calls.append(event)
            if event["event"] == "progress" and event["bytes"] > 0:
                raise Stop

        with self.assertRaises(Stop):
            dl.fetch(item, report, allow_loopback_http=True, disk_free=PLENTY)
        self.assertTrue(self.partial(item).exists())
        self.assertFalse(item.path.exists())
        self.assertEqual(self.fetch(item).read_bytes(), BODY)

    def test_two_concurrent_fetches_wait_for_each_other_and_do_not_corrupt(self):
        gate = threading.Event()

        def behave(h, n):
            if n == 1:
                gate.wait(5)
            serve_body(h)
        server = self.serve(behave)
        item = self.item(server.url)
        results, errors = [], []

        def run():
            try:
                results.append(dl.fetch(item, lambda e: None, allow_loopback_http=True,
                                        disk_free=PLENTY, sleep=lambda s: None))
            except Exception as error:  # pragma: no cover
                errors.append(error)

        first = threading.Thread(target=run); first.start()
        while not server.requests:
            threading.Event().wait(0.01)
        second = threading.Thread(target=run); second.start()
        threading.Event().wait(0.3)
        self.assertEqual(len(server.requests), 1)  # the second is waiting on the lock
        gate.set()
        first.join(10); second.join(10)
        self.assertEqual(errors, [])
        self.assertEqual(item.path.read_bytes(), BODY)
        self.assertEqual(len(server.requests), 1)  # the second reused the verified file
        self.assertEqual(len(results), 2)

    def test_a_planted_partial_symlink_is_not_followed(self):
        victim = self.root / "victim"
        victim.write_bytes(b"precious")
        server = self.serve(lambda h, n: serve_body(h))
        item = self.item(server.url)
        item.path.parent.mkdir(parents=True)
        os.symlink(victim, self.partial(item))
        with self.assertRaises(OSError):
            self.fetch(item)
        self.assertEqual(victim.read_bytes(), b"precious")


class PlanClearTests(Base):
    def setUp(self):
        super().setUp()
        self.config = self.root / "versions.json"
        self.config.write_text(json.dumps({"versions": {
            "2.2.4": {"ova_url": "https://example.test/a.ova", "ova_filename": "a.ova",
                      "ova_sha256": SHA, "ova_size": len(BODY), "boot_iso": "boot.iso"},
            "1.4.5": {"ova_url": "https://example.test/b.zip", "ova_filename": "b.zip",
                      "ova_sha256": SHA, "ova_size": len(BODY), "boot_iso": "boot.iso",
                      "boot_iso_version": "2.2.4"},
        }}))
        self.data = self.root / "data folder"
        (self.data / "images" / "original").mkdir(parents=True)

    def test_plan_lists_the_dependency_first_then_only_what_is_missing(self):
        listed = dl.plan(self.data, "1.4.5", config=self.config)
        self.assertEqual([i.version for i in listed], ["2.2.4", "1.4.5"])
        self.assertEqual(listed[0].host, "example.test")
        self.assertEqual(listed[1].size, len(BODY))
        extracted = self.data / "images" / "work" / "extract-224"
        extracted.mkdir(parents=True)
        (extracted / "boot.iso").write_bytes(b"x")
        self.assertEqual([i.version for i in dl.plan(self.data, "1.4.5", config=self.config)],
                         ["1.4.5"])

    def test_plan_skips_a_verified_archive_and_reports_the_partial(self):
        original = self.data / "images" / "original"
        (original / "a.ova").write_bytes(BODY)
        self.assertEqual([i.version for i in dl.plan(self.data, "1.4.5", config=self.config)],
                         ["1.4.5"])
        (original / "b.zip.partial").write_bytes(b"12345")
        item = dl.plan(self.data, "1.4.5", config=self.config)[0]
        self.assertEqual(item.have, 5)
        (original / "a.ova").write_bytes(b"corrupt")
        self.assertEqual([i.version for i in dl.plan(self.data, "2.2.4", config=self.config)],
                         ["2.2.4"])
        self.assertEqual(dl.plan(self.data, "2.2.4", config=self.config)[0].have, 0)

    def test_real_configuration_has_all_three_https_links(self):
        for version in ("1.4.5", "2.2.4", "3.0.5"):
            items = dl.plan(self.data, version)
            self.assertTrue(items[-1].url.startswith("https://"), version)
            self.assertEqual(items[-1].version, version)
        self.assertEqual([i.version for i in dl.plan(self.data, "1.4.5")], ["2.2.4", "1.4.5"])
        self.assertEqual(dl.plan(self.data, "1.4.5")[-1].host, "app.box.com")

    def test_clear_removes_archives_and_partials_only(self):
        original = self.data / "images" / "original"
        for name in ("a.ova", "a.ova.partial", "b.zip.partial", "README.md", "notes.txt",
                     "b.zip.rejected-1"):
            (original / name).write_bytes(b"x")
        (self.data / "images" / "work").mkdir()
        (self.data / "images" / "work" / "a.ova").write_bytes(b"keep")
        removed = dl.clear(self.data, config=self.config)
        self.assertEqual(sorted(p.name for p in removed), ["a.ova", "a.ova.partial", "b.zip.partial"])
        self.assertEqual(sorted(p.name for p in original.iterdir()),
                         ["README.md", "b.zip.rejected-1", "notes.txt"])
        self.assertTrue((self.data / "images" / "work" / "a.ova").exists())

    def test_clear_never_follows_a_symbolic_link(self):
        original = self.data / "images" / "original"
        outside = self.root / "outside"
        outside.mkdir()
        (outside / "precious").write_bytes(b"keep")
        (outside / "a.ova").write_bytes(b"keep")
        os.symlink(outside / "a.ova", original / "a.ova")      # link in place of an archive
        os.symlink(outside / "precious", original / "b.zip.partial")
        self.assertEqual(dl.clear(self.data, config=self.config), [])
        self.assertEqual((outside / "a.ova").read_bytes(), b"keep")
        self.assertEqual((outside / "precious").read_bytes(), b"keep")
        # a linked original folder is not entered at all
        (outside / "b.zip").write_bytes(b"keep")
        (self.data / "images" / "original").rename(self.data / "images" / "moved")
        os.symlink(outside, self.data / "images" / "original")
        self.assertEqual(dl.clear(self.data, config=self.config), [])
        self.assertEqual((outside / "b.zip").read_bytes(), b"keep")


class CommandLineTests(Base):
    def run_main(self, *argv, **kw):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = dl.main(list(argv), **kw)
        return code, [json.loads(line) for line in out.getvalue().splitlines()]

    def config_for(self, url):
        path = self.root / "versions.json"
        path.write_text(json.dumps({"versions": {"9.9": {
            "ova_url": url, "ova_filename": "image.zip", "ova_sha256": SHA,
            "ova_size": len(BODY), "boot_iso": "b.iso"}}}))
        return str(path)

    def test_fetch_prints_json_lines_and_exits_zero_only_on_done(self):
        server = self.serve(lambda h, n: serve_body(h))
        config = self.config_for(server.url)
        code, lines = self.run_main("fetch", "9.9", "--root", str(self.root), "--config", config,
                                    allow_loopback_http=True, disk_free=PLENTY)
        self.assertEqual(code, 0)
        self.assertEqual(lines[-1]["event"], "done")
        self.assertEqual(lines[-1]["version"], "9.9")
        self.assertEqual(Path(lines[-1]["path"]).read_bytes(), BODY)
        self.assertEqual({e["event"] for e in lines[:-1]}, {"progress"})
        self.assertEqual(set(lines[0]), {"event", "version", "bytes", "total"})

    def test_fetch_error_line_and_nonzero_exit(self):
        server = self.serve(lambda h, n: (h.send_response(404), h.send_header("Content-Length", "0"),
                                          h.end_headers()))
        config = self.config_for(server.url)
        code, lines = self.run_main("fetch", "9.9", "--root", str(self.root), "--config", config,
                                    allow_loopback_http=True, disk_free=PLENTY)
        self.assertEqual(code, 1)
        self.assertEqual(lines[-1]["event"], "error")
        self.assertEqual(lines[-1]["code"], "unavailable")
        self.assertEqual(set(lines[-1]), {"event", "version", "code", "message"})

    def test_command_line_refuses_plain_http_as_a_subprocess(self):
        server = self.serve(lambda h, n: serve_body(h))
        config = self.config_for(server.url)
        done = subprocess.run([sys.executable, "-I", "-B", str(ROOT / "scripts/image_download.py"),
                               "fetch", "9.9", "--root", str(self.root), "--config", config],
                              capture_output=True, text=True, timeout=60)
        self.assertEqual(done.returncode, 1)
        self.assertEqual(json.loads(done.stdout.splitlines()[-1])["code"], "insecure")
        self.assertEqual(server.requests, [])

    def test_plan_and_clear_commands(self):
        config = self.config_for("https://example.test/x")
        code, lines = self.run_main("plan", "9.9", "--root", str(self.root), "--config", config)
        self.assertEqual(code, 0)
        self.assertEqual(lines[0][0]["version"], "9.9")
        self.assertEqual(set(lines[0][0]), {"version", "url", "host", "size", "sha256", "path", "have"})
        original = self.root / "images" / "original"
        original.mkdir(parents=True)
        (original / "image.zip.partial").write_bytes(b"1")
        code, lines = self.run_main("clear", "--root", str(self.root), "--config", config)
        self.assertEqual(lines[0], [str(original / "image.zip.partial")])

    def test_sigterm_leaves_a_resumable_partial_and_no_process(self):
        sent = threading.Event()

        def behave(h, n):
            h.send_response(200)
            h.send_header("Content-Length", str(len(BODY)))
            h.end_headers()
            h.wfile.write(BODY[:50000])
            h.wfile.flush()
            sent.set()
            threading.Event().wait(10)
        server = self.serve(behave)
        config = self.config_for(server.url)
        # The subprocess may not use plain HTTP, so run main() in a child that
        # enables the test parameter the way a test legitimately can.
        child = subprocess.Popen(
            [sys.executable, "-I", "-B", "-c",
             "import importlib.util,sys\n"
             "s=importlib.util.spec_from_file_location('image_download',sys.argv[1])\n"
             "m=importlib.util.module_from_spec(s);s.loader.exec_module(m)\n"
             "sys.exit(m.main(sys.argv[2:],allow_loopback_http=True,disk_free=lambda f:10**12))",
             str(ROOT / "scripts/image_download.py"), "fetch", "9.9", "--root", str(self.root),
             "--config", config], stdout=subprocess.PIPE, text=True)
        try:
            self.assertTrue(sent.wait(10))
            partial = self.root / "images" / "original" / "image.zip.partial"
            for _ in range(100):
                if partial.exists() and partial.stat().st_size >= 50000:
                    break
                threading.Event().wait(0.05)
            child.send_signal(signal.SIGTERM)
            self.assertEqual(child.wait(10), 143)
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
            child.stdout.close()
        self.assertEqual(partial.stat().st_size, 50000)
        self.assertFalse((self.root / "images" / "original" / "image.zip").exists())
        item = dl.Item("9.9", server.url, "127.0.0.1", len(BODY), SHA,
                       self.root / "images" / "original" / "image.zip", 50000)
        # the first handler is still sleeping on its own thread; start a new server
        second = self.serve(lambda h, n: serve_body(h))
        item.url = second.url
        self.assertEqual(self.fetch(item).read_bytes(), BODY)
        self.assertEqual(second.requests[0]["headers"]["Range"], "bytes=50000-")

    def test_a_parent_that_goes_away_stops_the_download_and_keeps_the_partial(self):
        # The app is force-quit or crashes: the script must not keep running on its own.
        sent = threading.Event()

        def behave(h, n):
            h.send_response(200)
            h.send_header("Content-Length", str(len(BODY)))
            h.end_headers()
            h.wfile.write(BODY[:50000])
            h.wfile.flush()
            sent.set()
            threading.Event().wait(20)  # a stalled server: nothing more arrives
        server = self.serve(behave)
        config = self.config_for(server.url)
        out = self.root / "child-output.txt"
        # A stand-in for the app: it starts the download, prints the child's process id and waits.
        parent = subprocess.Popen(
            [sys.executable, "-I", "-B", "-c",
             "import subprocess,sys,time\n"
             "child=subprocess.Popen([sys.executable,'-I','-B','-c',\n"
             " 'import importlib.util,sys\\n'\n"
             " 's=importlib.util.spec_from_file_location(\"image_download\",sys.argv[1])\\n'\n"
             " 'm=importlib.util.module_from_spec(s);s.loader.exec_module(m)\\n'\n"
             " 'sys.exit(m.main(sys.argv[2:],allow_loopback_http=True,disk_free=lambda f:10**12))']\n"
             " +sys.argv[1:-1],stdout=open(sys.argv[-1],'w'),stdin=subprocess.DEVNULL)\n"
             "print(child.pid,flush=True)\n"
             "time.sleep(60)",
             str(ROOT / "scripts/image_download.py"), "fetch", "9.9", "--root", str(self.root),
             "--config", config, str(out)], stdout=subprocess.PIPE, text=True)
        child = None

        def alive(pid):
            try:
                os.kill(pid, 0)
                return True
            except ProcessLookupError:
                return False
        try:
            child = int(parent.stdout.readline())
            self.assertTrue(sent.wait(10))
            partial = self.root / "images" / "original" / "image.zip.partial"
            for _ in range(100):
                if partial.exists() and partial.stat().st_size >= 50000:
                    break
                threading.Event().wait(0.05)
            parent.kill()
            parent.wait()
            for _ in range(100):
                if not alive(child):
                    break
                threading.Event().wait(0.05)
            self.assertFalse(alive(child), "the download kept running after its parent went away")
        finally:
            if parent.poll() is None:
                parent.kill()
                parent.wait()
            parent.stdout.close()
            if child is not None and alive(child):
                os.kill(child, signal.SIGKILL)
        self.assertEqual(partial.stat().st_size, 50000)
        self.assertFalse((self.root / "images" / "original" / "image.zip").exists())


if __name__ == "__main__":
    unittest.main()
