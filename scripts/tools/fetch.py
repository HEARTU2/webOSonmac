#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Download the archives listed in sources.json and check each one.

For each component that is the archive it is built or unpacked from. Further ones
are listed where that archive is not the source ("source") and for each library
built into a component ("includes"); several components may share one archive. A
file is kept only if its SHA-256 matches the pin.

usage: scripts/tools/fetch.py <folder>

A file already in the folder that is the pinned one (its SHA-256 matches) is kept
and not fetched again, so a folder that holds the archives can be given to it.
"""
import argparse
import hashlib
import http.client
import json
from pathlib import Path
import sys
import urllib.error
import urllib.parse
import urllib.request

SOURCES = Path(__file__).resolve().with_name("sources.json")
FIELDS = ("name", "version", "url", "sha256", "licence", "files")
# What a library built into a component must say, and each archive listed as a
# component's source.
LIBRARY_FIELDS = ("name", "version", "licence", "url", "sha256")
ARCHIVE_FIELDS = ("url", "sha256")


class Mismatch(Exception):
    """The downloaded file is not the pinned one."""


def load(path):
    """The list of components in a sources file, each with every field."""
    components = json.loads(Path(path).read_text())

    def require(record, fields, what):
        missing = [field for field in fields if not record.get(field)]
        if missing:
            raise ValueError(f"{path}: {what} lacks {', '.join(missing)}")

    for component in components:
        require(component, FIELDS, component.get("name", "an entry"))
        for record in component.get("source", []):
            require(record, ARCHIVE_FIELDS, f"a source of {component['name']}")
        for library in component.get("includes", []):
            require(library, LIBRARY_FIELDS,
                    library.get("name", "an included library"))
    # One folder holds all the archives, so a file name stands for one of them.
    pins = {}
    for _, record in _records(components):
        pin = (record["url"], record["sha256"])
        if pins.setdefault(saved_name(record), pin) != pin:
            raise ValueError(f"{path}: two different archives are saved as "
                             f"{saved_name(record)}")
    return components


def _records(components):
    """(component or library, record) for every archive the list names."""
    for component in components:
        for record in (component, *component.get("source", [])):
            yield component, record
        for library in component.get("includes", []):
            yield library, library


def entries(components):
    """All that is shipped under a licence of its own: each component, and each
    library built into one, as {name, version, licence, sources}. `sources` are the
    records of the archives that hold its source."""
    found = []
    for component in components:
        built_in = [(library, [library]) for library in component.get("includes", [])]
        for entry, sources in [(component, component.get("source") or [component]),
                               *built_in]:
            found.append({**{field: entry[field]
                             for field in ("name", "version", "licence")},
                          "sources": sources})
    return found


def archives(components):
    """(component or library, record) for each archive to download, once each: what
    is built or unpacked, and what holds the source of what is shipped."""
    found = {}
    for owner, record in _records(components):
        found.setdefault(saved_name(record), (owner, record))
    return list(found.values())


def source_archives(components):
    """{file name: record} of the archives that hold the source of what is shipped."""
    return {saved_name(record): record
            for entry in entries(components) for record in entry["sources"]}


def check_address(url):
    parts = urllib.parse.urlsplit(url)
    # Plain HTTP is only for a server on this computer, which the tests use.
    local = parts.scheme == "http" and parts.hostname == "127.0.0.1"
    if parts.scheme != "https" and not local:
        raise ValueError(f"only https downloads are accepted: {url}")


def _plain(name, where):
    if name in ("", ".", "..") or "/" in name or "\0" in name:
        raise ValueError(f"no usable file name in {where}")
    return name


def file_name(url):
    """The last part of an address, as the name of a file."""
    return _plain(urllib.parse.unquote(
        urllib.parse.urlsplit(url).path.rsplit("/", 1)[-1]), url)


def saved_name(record):
    """The name an archive is saved under: its "file", where the end of its address
    does not tell what it is, or else that end."""
    if "file" not in record:
        return file_name(record["url"])
    return _plain(record["file"], repr(record["file"]))


class CheckedRedirects(urllib.request.HTTPRedirectHandler):
    """Mirrors redirect; each new address must pass the same check."""

    def redirect_request(self, request, reply, code, message, headers, address):
        check_address(address)
        return super().redirect_request(request, reply, code, message, headers, address)


def has(component, folder):
    """Whether the folder already holds the archive, byte for byte as pinned. Only an
    ordinary file counts, not a link to one."""
    target = Path(folder) / saved_name(component)
    if target.is_symlink() or not target.is_file():
        return False
    digest = hashlib.sha256()
    try:
        with open(target, "rb") as file:
            while block := file.read(1 << 20):
                digest.update(block)
    except OSError:
        return False
    return digest.hexdigest() == component["sha256"]


def fetch(component, folder, kept=None):
    """Download one archive into the folder and return the file's path.

    An archive already there that is the pinned one is kept, and nothing is asked
    for: if `kept` is a list, the path is added to it. Raises Mismatch, keeping
    nothing, if the content is not what is pinned.
    """
    url = component["url"]
    check_address(url)
    folder = Path(folder)
    target = folder / saved_name(component)
    if has(component, folder):
        if kept is not None:
            kept.append(target)
        return target
    folder.mkdir(parents=True, exist_ok=True)
    part = target.with_name(target.name + ".part")
    opener = urllib.request.build_opener(CheckedRedirects)
    request = urllib.request.Request(url, headers={"User-Agent": "tool-fetch"})
    digest = hashlib.sha256()
    try:
        with opener.open(request, timeout=60) as reply, open(part, "wb") as output:
            while block := reply.read(1 << 20):
                digest.update(block)
                output.write(block)
        if digest.hexdigest() != component["sha256"]:
            raise Mismatch(f"{target.name}: expected SHA-256 {component['sha256']}, "
                           f"got {digest.hexdigest()}")
        part.replace(target)
    except urllib.error.HTTPError as error:
        error.close()  # the refusal still carries its status and reason
        raise
    finally:
        part.unlink(missing_ok=True)
    return target


def main(arguments=None, sources=SOURCES):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("folder")
    options = parser.parse_args(arguments)
    failed = False
    for owner, record in archives(load(sources)):
        what = f"{owner['name']} {owner['version']}"
        already = []
        try:
            path = fetch(record, options.folder, kept=already)
        except (Mismatch, OSError, ValueError, http.client.HTTPException) as error:
            print(f"FAILED {what}: {error}", flush=True)
            failed = True
        else:
            note = " (already here)" if already else ""
            print(f"OK     {what}: {path.name}{note}", flush=True)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
