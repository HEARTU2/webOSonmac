#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Downloader for the original webOS SDK emulator images (standard library only).

The images are proprietary Palm/HP software hosted by third parties and are never
bundled. Nothing here runs without the caller having obtained consent; this
module only enforces how a download is done:

  * HTTPS only, redirects included, certificates verified against the system certificate file (not the Keychain);
  * never more bytes than the profile expects;
  * SHA-256 and size are checked before a file is moved into place;
  * a partial download is kept as `<archive>.partial` and resumed with Range;
  * a few automatic retries with 2, 4, 8 second waits;
  * a free-space check before the first request;
  * requests carry only Host, User-Agent, Accept, Connection and Range.

Command line (the app drives this one, reading JSON lines):
  image_download.py plan  <version> --root DIR     print the items still needed
  image_download.py fetch <version> --root DIR     download one item, JSON lines
  image_download.py clear --root DIR               remove downloaded archives

`--root` is the folder that holds `images/original`. Two fetches of the same item
do not run side by side: the second waits for the first, then reuses its file.
`fetch` stops as SIGTERM stops it, keeping the `.partial` to resume from, when the
process that started it goes away (the app was force-quit or crashed), so that no
download is left running on its own.
"""
import argparse
import contextlib
import dataclasses
import errno
import fcntl
import hashlib
import http.client
import json
import os
import shutil
import signal
import ssl
import sys
import threading
import time
import urllib.parse
import uuid
from pathlib import Path
from typing import Callable, Optional

CONFIG = Path(__file__).resolve().parent.parent / "configs" / "versions.json"
USER_AGENT = "webOSonmac"
TIMEOUT = 30
RETRY_WAITS = (2, 4, 8)
MARGIN = 5_000_000_000  # bytes that must stay free beyond the download itself
MAX_REDIRECTS = 5
CHUNK = 1 << 20
LOOPBACK = {"127.0.0.1", "localhost", "::1"}


class DownloadError(Exception):
    """`code` is one of space, network, unavailable, mismatch, too_large, insecure."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


@dataclasses.dataclass
class Item:
    version: str
    url: str
    host: str
    size: int
    sha256: str
    path: Path
    have: int


class _Retry(Exception):
    """A failure worth another attempt (connection, timeout, 5xx, short body)."""


def human(n: int) -> str:
    return f"{n / 1_000_000:.0f} MB" if n < 1_000_000_000 else f"{n / 1_000_000_000:.1f} GB"


def original_dir(root: Path) -> Path:
    return Path(root) / "images" / "original"


def _load(config: Optional[Path] = None) -> dict:
    with open(config or CONFIG) as handle:
        return json.load(handle)["versions"]


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        while chunk := handle.read(CHUNK):
            digest.update(chunk)
    return digest.hexdigest()


def _is_verified(path: Path, size: int, sha256: str) -> bool:
    try:
        info = os.lstat(path)
    except OSError:
        return False
    import stat as _stat
    if not _stat.S_ISREG(info.st_mode) or info.st_size != size:
        return False
    return _sha256_file(path) == sha256


def _item(root: Path, version: str, cfg: dict) -> Item:
    url = cfg.get("ova_url", "")
    path = original_dir(root) / cfg["ova_filename"]
    partial = Path(str(path) + ".partial")
    try:
        have = os.lstat(partial).st_size
    except OSError:
        have = 0
    return Item(version, url, urllib.parse.urlsplit(url).hostname or "", int(cfg["ova_size"]),
                cfg["ova_sha256"], path, have)


def plan(root: Path, version: str, *, config: Optional[Path] = None) -> list:
    """What still has to be downloaded, dependency first.

    An item is listed when its verified archive is absent. The boot-disc source
    (`boot_iso_version`) is listed only when its boot ISO is not yet extracted
    and its verified archive is absent; an archive already extracted needs
    nothing again, and a verified archive is never fetched a second time."""
    versions = _load(config)
    if version not in versions:
        raise KeyError(version)
    root = Path(root)
    cfg = versions[version]
    items = []
    source = cfg.get("boot_iso_version")
    if source and source != version:
        source_cfg = versions[source]
        tag = source.replace(".", "")
        extracted = root / "images" / "work" / f"extract-{tag}" / cfg["boot_iso"]
        entry = _item(root, source, source_cfg)
        if not extracted.exists() and not _is_verified(entry.path, entry.size, entry.sha256):
            items.append(entry)
    entry = _item(root, version, cfg)
    if not _is_verified(entry.path, entry.size, entry.sha256):
        items.append(entry)
    return items


def clear(root: Path, *, config: Optional[Path] = None) -> list:
    """Remove the archives listed in the configuration, and their `.partial` files,
    from images/original. Nothing else is touched, and nothing is followed through
    a symbolic link: a link in place of an archive is left alone, and a linked
    images or original folder is not entered."""
    import stat as _stat
    removed = []
    folder = original_dir(root)
    for part in (Path(root) / "images", folder):
        try:
            if _stat.S_ISLNK(os.lstat(part).st_mode):
                return removed
        except OSError:
            return removed
    for cfg in _load(config).values():
        name = cfg["ova_filename"]
        for candidate in (name, name + ".partial"):
            target = folder / candidate
            try:
                if _stat.S_ISREG(os.lstat(target).st_mode):
                    os.unlink(target)
                    removed.append(target)
            except OSError:
                continue
    return removed


@contextlib.contextmanager
def _locked_partial(partial: Path):
    """Open `<archive>.partial` and hold an exclusive lock on it. A second fetch of
    the same item waits here; the partial is never written by two at once."""
    flags = os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW
    while True:
        fd = os.open(partial, flags, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            try:  # the holder before us may have renamed or removed it
                same = os.stat(partial).st_ino == os.fstat(fd).st_ino
            except OSError:
                same = False
        except BaseException:
            os.close(fd)
            raise
        if same:
            break
        os.close(fd)
    try:
        yield fd
    finally:
        os.close(fd)


def _check_url(url: str, allow_loopback_http: bool) -> urllib.parse.SplitResult:
    try:
        parts = urllib.parse.urlsplit(url)
        parts.port  # a bad port raises ValueError here, not later
    except ValueError:
        raise DownloadError("unavailable", "The link redirected to an address that is not "
                                           "valid. Nothing was installed.")
    if parts.scheme == "https" and parts.hostname:
        return parts
    if (allow_loopback_http and parts.scheme == "http" and parts.hostname in LOOPBACK):
        return parts
    raise DownloadError("insecure", f"Refusing {parts.scheme or 'unknown'} address; "
                                    "downloads must use HTTPS.")


def _open(item_url: str, start: int, allow_loopback_http: bool, context) -> http.client.HTTPResponse:
    url = item_url
    for _ in range(MAX_REDIRECTS + 1):
        parts = _check_url(url, allow_loopback_http)
        try:
            if parts.scheme == "https":
                conn = http.client.HTTPSConnection(parts.hostname, parts.port, timeout=TIMEOUT,
                                                   context=context)
            else:
                conn = http.client.HTTPConnection(parts.hostname, parts.port, timeout=TIMEOUT)
            target = parts.path or "/"
            if parts.query:
                target += "?" + parts.query
            conn.putrequest("GET", target, skip_accept_encoding=True)
            conn.putheader("User-Agent", USER_AGENT)
            conn.putheader("Accept", "*/*")
            conn.putheader("Connection", "close")
            if start:
                conn.putheader("Range", f"bytes={start}-")
            conn.endheaders()
            response = conn.getresponse()
        except ssl.SSLError as error:
            raise DownloadError("network", f"Secure connection failed: {error}")
        except (OSError, http.client.HTTPException) as error:
            raise _Retry(f"{type(error).__name__}: {error}")
        if response.status in (301, 302, 303, 307, 308):
            location = response.getheader("Location")
            response.close()
            conn.close()  # the redirect's own connection, which nothing reads from again
            if not location:
                raise DownloadError("unavailable", "The link redirected nowhere.")
            try:
                url = urllib.parse.urljoin(url, location)
            except ValueError:
                raise DownloadError("unavailable", "The link redirected to an address that is "
                                                   "not valid. Nothing was installed.")
            continue
        response.conn = conn  # keep the connection alive while the body is read
        return response
    raise DownloadError("unavailable", "The link redirected too many times.")


def _page_error(item: Item, what: str) -> DownloadError:
    return DownloadError("mismatch", f"The link answered with {what}, not the image. "
                                     "Nothing was installed. Use Import to supply a file you "
                                     "are entitled to use.")


def _attempt(item: Item, partial: Path, fd: int, report, allow_loopback_http, context):
    have = os.fstat(fd).st_size
    response = _open(item.url, have, allow_loopback_http, context)
    try:
        status = response.status
        kind = (response.getheader("Content-Type") or "").lower()
        if status == 416:
            os.ftruncate(fd, 0)
            raise _Retry("the server refused the resume point; starting again")
        if 400 <= status < 500:
            raise DownloadError("unavailable", f"The link is not available (HTTP {status}). "
                                               "Nothing was installed. Retry later, or use Import "
                                               "to supply a file you are entitled to use.")
        if status >= 500:
            raise _Retry(f"server error {status}")
        if status not in (200, 206):
            raise DownloadError("unavailable", f"Unexpected answer (HTTP {status}). Nothing was "
                                               "installed.")
        if kind.startswith("text/html"):
            raise _page_error(item, "a web page")
        if status == 206:
            rng = response.getheader("Content-Range") or ""
            try:
                start = int(rng.split()[1].split("-")[0]) if rng.startswith("bytes ") else -1
            except (IndexError, ValueError):
                start = -1
            if start != have:
                os.ftruncate(fd, 0)
                raise _Retry("the server resumed from the wrong place; starting again")
        else:
            if have:
                os.ftruncate(fd, 0)
                have = 0
        os.lseek(fd, have, os.SEEK_SET)
        remaining = item.size - have
        declared = response.getheader("Content-Length")
        if declared is not None and declared.isdigit():
            declared = int(declared)
            if declared > remaining:
                raise DownloadError("too_large", "The server offered more data than the image "
                                                 "should contain. Nothing was installed.")
            if declared < remaining and status == 200:
                raise _page_error(item, "a file of the wrong size")
        written = have
        last = 0.0
        report({"event": "progress", "version": item.version, "bytes": written, "total": item.size})
        while written < item.size:
            try:
                chunk = response.read1(min(CHUNK, item.size - written))
            except (OSError, http.client.HTTPException) as error:
                raise _Retry(f"{type(error).__name__}: {error}")
            if not chunk:
                break
            os.write(fd, chunk)
            written += len(chunk)
            now = time.monotonic()
            if now - last >= 0.2 or written >= item.size:
                last = now
                report({"event": "progress", "version": item.version, "bytes": written,
                        "total": item.size})
        if written < item.size:
            raise _Retry("the connection ended early")
    finally:
        response.close()
        response.conn.close()


def fetch(item: Item, report: Callable[[dict], None], *, attempts: int = 3,
          sleep=time.sleep, allow_loopback_http: bool = False,
          disk_free: Optional[Callable[[str], int]] = None) -> Path:
    try:
        return _fetch(item, report, attempts, sleep, allow_loopback_http, disk_free)
    except OSError as error:
        if error.errno in (errno.ENOSPC, errno.EDQUOT):
            raise DownloadError("space", "The disk is full. Free some space and retry; "
                                         "progress is kept.")
        raise


def _fetch(item, report, attempts, sleep, allow_loopback_http, disk_free) -> Path:
    """Download `item` to `item.path`, resuming `<path>.partial` if there is one.

    `allow_loopback_http` exists for tests only; it has no command-line flag and
    no environment switch. `disk_free` lets tests inject the free space."""
    import stat as _stat
    path = Path(item.path)
    partial = Path(str(path) + ".partial")
    _check_url(item.url, allow_loopback_http)
    path.parent.mkdir(parents=True, exist_ok=True)
    context = ssl.create_default_context()
    with _locked_partial(partial) as fd:
        # An archive already in place (maybe from the fetch we waited for).
        if os.path.lexists(path):
            if _is_verified(path, item.size, item.sha256):
                _drop_partial(partial)
                report({"event": "progress", "version": item.version, "bytes": item.size,
                        "total": item.size})
                return path
        if os.fstat(fd).st_size > item.size:
            os.ftruncate(fd, 0)  # longer than the image can be: never trusted
        remaining = item.size - os.fstat(fd).st_size
        free = (disk_free or (lambda folder: shutil.disk_usage(folder).free))(str(path.parent))
        if free < remaining + MARGIN:
            raise DownloadError("space", f"Not enough free space: {human(remaining + MARGIN)} is "
                                         f"needed and {human(free)} is free.")
        if os.path.lexists(path):  # only now: a refusal above leaves the user's file in place
            os.rename(path, f"{path}.rejected-{uuid.uuid4()}")
        failure = "network error"
        for attempt in range(1, max(1, attempts) + 1):
            if attempt > 1:
                sleep(RETRY_WAITS[min(attempt - 2, len(RETRY_WAITS) - 1)])
                report({"event": "retry", "version": item.version, "attempt": attempt})
            try:
                _attempt(item, partial, fd, report, allow_loopback_http, context)
                break
            except _Retry as error:
                failure = str(error)
        else:
            raise DownloadError("network", f"The download could not be completed ({failure}). "
                                           "Progress is kept; retry, or use Import to supply a "
                                           "file you are entitled to use.")
        os.fsync(fd)
        if os.fstat(fd).st_size != item.size or _sha256_file(partial) != item.sha256:
            os.ftruncate(fd, 0)
            _drop_partial(partial)
            raise DownloadError("mismatch", "The downloaded file is not the expected image "
                                            "(checksum or size differs), so it was discarded and "
                                            "nothing was installed. Use Import to supply a file "
                                            "you are entitled to use.")
        os.rename(partial, path)
    return path


def _drop_partial(partial: Path) -> None:
    with contextlib.suppress(OSError):
        os.unlink(partial)


# --------------------------------------------------------------------------
# command line
# --------------------------------------------------------------------------
def _stop_with_parent(interval: float = 0.5) -> None:
    """Send this process SIGTERM once the process that started it has gone (it is then
    adopted by another, so the parent id changes). The SIGTERM handler ends the fetch
    the usual way, with the `.partial` file kept. Nothing is watched for a process
    started by launchd itself."""
    parent = os.getppid()
    if parent == 1:
        return

    def watch():
        while os.getppid() == parent:
            time.sleep(interval)
        os.kill(os.getpid(), signal.SIGTERM)
    threading.Thread(target=watch, name="parent-watch", daemon=True).start()


def _emit(event: dict) -> None:
    sys.stdout.write(json.dumps(event) + "\n")
    sys.stdout.flush()


def main(argv=None, *, allow_loopback_http: bool = False, sleep=time.sleep,
         disk_free=None) -> int:
    ap = argparse.ArgumentParser(prog="image_download.py", description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("plan", "fetch"):
        s = sub.add_parser(name)
        s.add_argument("version")
        s.add_argument("--root", required=True)
        s.add_argument("--config", help=argparse.SUPPRESS)
    s = sub.add_parser("clear")
    s.add_argument("--root", required=True)
    s.add_argument("--config", help=argparse.SUPPRESS)
    args = ap.parse_args(argv)
    config = Path(args.config) if args.config else None
    root = Path(args.root)

    if args.cmd == "clear":
        print(json.dumps([str(p) for p in clear(root, config=config)]))
        return 0
    try:
        items = plan(root, args.version, config=config)
    except KeyError:
        print(f"unknown version {args.version}", file=sys.stderr)
        return 2
    if args.cmd == "plan":
        print(json.dumps([{**dataclasses.asdict(i), "path": str(i.path)} for i in items]))
        return 0
    # fetch: the requested version itself (its dependency is its own fetch)
    versions = _load(config)
    target = _item(root, args.version, versions[args.version])
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(SystemExit(143)))
    _stop_with_parent()
    try:
        path = fetch(target, _emit, sleep=sleep, allow_loopback_http=allow_loopback_http,
                     disk_free=disk_free)
    except DownloadError as error:
        _emit({"event": "error", "version": args.version, "code": error.code,
               "message": error.message})
        return 1
    except KeyboardInterrupt:
        _emit({"event": "error", "version": args.version, "code": "network",
               "message": "Cancelled. Progress is kept; run it again to resume."})
        return 130
    except Exception as error:
        _emit({"event": "error", "version": args.version, "code": "network",
               "message": f"The download stopped unexpectedly ({type(error).__name__}: {error}). "
                          "Progress is kept; retry, or use Import."})
        return 1
    _emit({"event": "done", "version": args.version, "path": str(path)})
    return 0


if __name__ == "__main__":
    sys.exit(main())
