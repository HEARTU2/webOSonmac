#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""The licence material of the tools an app carries.

sources.json names, for each component and each library built into Python, the
files of its source archive that state its terms, with the SHA-256 of each text:
a whole file, or with "lines" so many lines from its start, which hold a notice.
From the pinned archives they are written into <prefix>/licences/<name>/, where
bundle.py takes them from into the app's Contents/Resources/Licences. Only the
named files are read, and nothing of an archive is run. A text listed as
"notices" is not a file of an archive: notices.py gathers it from a build, and it
is checked here like the others.

An app that carries tools must have a list that says which component each of its
files belongs to, every listed text, and notices that name each name, version and
licence. app_problems() is what the app's checks ask.

usage: scripts/tools/licences.py <sources-folder> <prefix>
"""
import argparse
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import tarfile
import tempfile

# Found beside this file, however it is started ("python3 -I" would not look here).
sys.path.insert(0, str(Path(__file__).resolve().parent))
import check  # noqa: E402
import fetch  # noqa: E402

# In the tools folder: {file: its component}.
LISTING = "COMPONENTS.json"
# Where an app keeps what concerns this file.
APP_TOOLS = "Contents/Resources/Tools"
APP_LICENCES = "Contents/Resources/Licences"
APP_NOTICES = "Contents/Resources/THIRD_PARTY_NOTICES.md"
NAMED = ("name", "version", "licence")


class Unusable(Exception):
    """The archives cannot give the listed licence texts."""


# --- what is listed -------------------------------------------------------

def listing_entry(name, components):
    """What COMPONENTS.json says about a file of the tools: the one component that
    claims it. Raises ValueError if none does, or more than one."""
    claims = [component for component in components
              if any(fnmatch.fnmatchcase(name, glob) for glob in component["files"])]
    if not claims:
        raise ValueError(f"{name} belongs to no component in sources.json")
    if len(claims) > 1:
        names = ", ".join(component["name"] for component in claims)
        raise ValueError(f"{name} is claimed by more than one component: {names}")
    entry = {field: claims[0][field] for field in NAMED}
    # The interpreter has other projects' libraries built into it.
    if name == check.INTERPRETER and "includes" in claims[0]:
        entry["includes"] = [{field: library[field] for field in NAMED}
                             for library in claims[0]["includes"]]
    return entry


def text_name(spec):
    """The name a listed text is kept under, below its component's folder."""
    if "notices" in spec:
        return spec["notices"]
    return spec["member"] + (".header.txt" if "lines" in spec else "")


def listed_texts(components):
    """(entry's name, record of the archive, record of the text) for every one."""
    return [(entry["name"], source, spec) for entry in fetch.entries(components)
            for source in entry["sources"] for spec in source.get("licence_files", [])]


# --- taking the texts from the archives -----------------------------------

def _check_text(spec):
    parts = spec["member"].split("/")
    if len(parts) < 2 or any(part in ("", ".", "..") or "\0" in part for part in parts):
        raise Unusable(f"{spec['member']!r} is no usable name for a file in an archive")
    if "lines" in spec and not (isinstance(spec["lines"], int) and spec["lines"] > 0):
        raise Unusable(f"{spec['member']}: \"lines\" must be a number above zero")


def _read(path, sha256, wanted):
    """{member: content} for the wanted files of an archive that must be the pinned
    one. Nothing else is read out of it."""
    if not path.is_file():
        raise Unusable(f"{path} is not there; scripts/tools/fetch.py downloads it")
    # Checked and read through one open file: what was checked is what is used.
    with open(path, "rb") as file:
        digest = hashlib.sha256()
        while block := file.read(1 << 20):
            digest.update(block)
        if digest.hexdigest() != sha256:
            raise Unusable(f"{path} is not the pinned archive: "
                           f"SHA-256 {digest.hexdigest()}")
        file.seek(0)
        found = {}
        with tarfile.open(fileobj=file, mode="r:*") as archive:
            for member in archive:
                if member.name in wanted:
                    if not member.isreg():
                        raise Unusable(f"{member.name} in {path.name} is not an "
                                       "ordinary file")
                    found[member.name] = archive.extractfile(member).read()
                    if len(found) == len(wanted):
                        break
    missing = sorted(wanted - set(found))
    if missing:
        raise Unusable(f"{path.name} holds no {', '.join(missing)}")
    return found


def _write(folder, name, spec, content):
    """Writes one text under <folder>/<name>/, if it is the listed one."""
    if "lines" in spec:
        lines = content.splitlines(keepends=True)
        if len(lines) < spec["lines"]:
            raise Unusable(f"{name}: {spec['member']} has fewer than "
                           f"{spec['lines']} lines")
        content = b"".join(lines[:spec["lines"]])
    found = hashlib.sha256(content).hexdigest()
    if found != spec["sha256"]:
        raise Unusable(f"{name}: the text of {spec['member']} has SHA-256 {found}, "
                       f"where sources.json lists {spec['sha256']}")
    target = folder / name / text_name(spec)
    target.parent.mkdir(parents=True, exist_ok=True)
    with open(target, "xb") as output:
        output.write(content)
    target.chmod(0o644)


def collect(sources, prefix, components):
    """Writes into <prefix>/licences, which must not be there yet, every licence
    text that the components list as a file of an archive in `sources`. If anything
    fails, no licences folder is made."""
    prefix = Path(prefix)
    folder = prefix / "licences"
    archives = {}
    for name, source, spec in listed_texts(components):
        if "notices" in spec:
            continue  # gathered from the build, by notices.py
        _check_text(spec)
        archives.setdefault(fetch.saved_name(source),
                            (source["sha256"], []))[1].append((name, spec))
    if os.path.lexists(folder):
        raise Unusable(f"{folder} is there already")
    prefix.mkdir(parents=True, exist_ok=True)
    # Written aside, in a folder of this run's own, and moved into place only when
    # it is complete.
    aside = Path(tempfile.mkdtemp(prefix=".licences-", dir=prefix))
    try:
        made = aside / "licences"
        made.mkdir()
        for archive, (sha256, texts) in archives.items():
            contents = _read(Path(sources) / archive, sha256,
                             {spec["member"] for _, spec in texts})
            for name, spec in texts:
                _write(made, name, spec, contents[spec["member"]])
        os.rename(made, folder)
    finally:
        shutil.rmtree(aside)


# --- checking -------------------------------------------------------------

def _files(folder, unreadable):
    """{path from the folder: whether it is a link} for every file and link in it."""
    found = {}

    def unlisted(error):
        unreadable.append(f"{Path(error.filename).relative_to(folder).as_posix()}: "
                          f"cannot be read: {error.strerror}")

    for where, folders, files in os.walk(folder, onerror=unlisted):
        links = [name for name in folders if os.path.islink(os.path.join(where, name))]
        for name in files + links:
            path = Path(where) / name
            found[path.relative_to(folder).as_posix()] = os.path.islink(path)
    return found


def text_problems(folder, components):
    """Why the folder does not hold, byte for byte, exactly the licence texts that
    the components list, each under its component's name."""
    folder = Path(folder)
    listed = {f"{name}/{text_name(spec)}": spec
              for name, _, spec in listed_texts(components)}
    named = {name.split("/", 1)[0] for name in listed}
    problems = [f"{entry['name']}: sources.json names no licence text for it"
                for entry in fetch.entries(components) if entry["name"] not in named]
    if folder.is_symlink() or not folder.is_dir():
        return problems + [f"{folder.name}: the folder of licence texts is not there"]
    unreadable = []
    present = _files(folder, unreadable)
    problems += [f"{folder.name}/{problem}" for problem in unreadable]
    for name in sorted(set(listed) | set(present)):
        where = f"{folder.name}/{name}"
        if present.get(name):
            problems.append(f"{where}: is a link")
        elif name not in listed:
            problems.append(f"{where}: is not a listed licence text")
        elif name not in present:
            problems.append(f"{where}: the licence text is missing")
        else:
            try:
                content = (folder / name).read_bytes()
            except OSError as error:
                problems.append(f"{where}: cannot be read: {error.strerror}")
                continue
            if hashlib.sha256(content).hexdigest() != listed[name]["sha256"]:
                problems.append(f"{where}: is not the listed text")
    return problems


def listing_problems(tools, components):
    """Why COMPONENTS.json does not say, for exactly the files in the tools folder,
    which component each belongs to."""
    tools = Path(tools)
    if tools.is_symlink() or not tools.is_dir():
        return ["Tools: is not a folder"]
    if (tools / LISTING).is_symlink():
        return [f"Tools/{LISTING}: is a link"]
    try:
        listing = json.loads((tools / LISTING).read_bytes())
        if not isinstance(listing, dict):
            raise ValueError("it does not list files")
    except (OSError, ValueError) as error:
        return [f"Tools/{LISTING}: cannot be read: {error}"]
    problems = []
    present = _files(tools, problems)
    present.pop(LISTING, None)
    problems = [f"Tools/{problem}" for problem in problems]
    for name, link in sorted(present.items()):
        if link:
            problems.append(f"Tools/{name}: is a link")
        elif name not in listing:
            problems.append(f"Tools/{name}: is not listed in {LISTING}")
        else:
            try:
                expected = listing_entry(name, components)
            except ValueError as error:
                problems.append(f"Tools/{error}")
                continue
            if listing[name] != expected:
                problems.append(f"Tools/{name}: {LISTING} does not say what "
                                f"sources.json does: {expected['name']} "
                                f"{expected['version']}, {expected['licence']}")
    problems += [f"Tools/{name}: is listed but is not there"
                 for name in sorted(set(listing) - set(present))]
    return problems


def notice_problems(text, components):
    """The names, versions and licences that no table row of the notices gives."""
    rows = set()
    for line in text.splitlines():
        cells = [cell.strip() for cell in line.strip().split("|")]
        if len(cells) >= 5 and not cells[0]:
            rows.add(tuple(cells[1:4]))
    return [f"THIRD_PARTY_NOTICES.md: no table row gives {entry['name']} "
            f"{entry['version']} with the licence {entry['licence']}"
            for entry in fetch.entries(components)
            if tuple(entry[field] for field in NAMED) not in rows]


def app_problems(app, components):
    """What an app that carries tools lacks of their licence material. An app
    without a tools folder carries none and needs none."""
    app = Path(app)
    if not os.path.lexists(app / APP_TOOLS):
        return []
    problems = listing_problems(app / APP_TOOLS, components)
    problems += text_problems(app / APP_LICENCES, components)
    try:
        notices = (app / APP_NOTICES).read_text(encoding="utf-8")
    except (OSError, ValueError) as error:
        return problems + [f"THIRD_PARTY_NOTICES.md: cannot be read: {error}"]
    return problems + notice_problems(notices, components)


# --- command --------------------------------------------------------------

def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("sources", type=Path, metavar="sources-folder")
    parser.add_argument("prefix", type=Path)
    options = parser.parse_args(arguments)
    try:
        collect(options.sources, options.prefix, fetch.load(fetch.SOURCES))
    except (Unusable, OSError, ValueError, KeyError, tarfile.TarError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    print(f"wrote the licence texts into {options.prefix / 'licences'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
