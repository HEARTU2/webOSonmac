#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""The stamp that ties a built prefix to the sources it was built from.

At the end of a build, build.sh writes <prefix>/BUILT-FROM.json: each archive of
sources.json with the SHA-256 that it checked before building, and each program,
library and firmware file that came out, with that file's SHA-256. bundle.py and
check.py refuse a prefix without it, one built from other archives than
sources.json now pins, and one whose files are not those the build made. Without
this, a prefix kept across a change of version would ship old programs beside the
sources of new ones. Python's files and the licence texts need no stamp:
sources.json pins their content.

usage: scripts/tools/stamp.py <prefix>
with one line "<name> <file> <sha256>" on standard input for each archive that was
built from.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import sys

# Found beside this file, however it is started ("python3 -I" would not look here).
sys.path.insert(0, str(Path(__file__).resolve().parent))
import fetch  # noqa: E402

STAMP = "BUILT-FROM.json"
# The folders of a prefix that the build fills with what it made.
BUILT = ("bin", "lib", "share")
AGAIN = "build the prefix again with scripts/tools/build.sh"


class Unusable(Exception):
    """A prefix has no stamp that can be read."""


def _sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as file:
        while block := file.read(1 << 20):
            digest.update(block)
    return digest.hexdigest()


def _built_files(prefix):
    """The files and links in the folders the build fills, as paths from the prefix."""
    names = []
    for top in BUILT:
        for folder, folders, files in os.walk(prefix / top):
            links = [name for name in folders
                     if os.path.islink(os.path.join(folder, name))]
            names += [(Path(folder) / name).relative_to(prefix).as_posix()
                      for name in files + links]
    return sorted(names)


def write(prefix, archives):
    """Writes the stamp of a prefix that has just been built from `archives`,
    {file name: SHA-256}. A stamp that is there is never written over."""
    prefix = Path(prefix)
    files = {name: _sha256(prefix / name) for name in _built_files(prefix)
             if not os.path.islink(prefix / name)}
    with open(prefix / STAMP, "x", encoding="utf-8") as output:
        json.dump({"archives": archives, "files": files}, output, indent=2,
                  sort_keys=True)
        output.write("\n")


def read(prefix):
    """The stamp of a prefix, as {"archives": ..., "files": ...}."""
    path = Path(prefix) / STAMP
    if path.is_symlink():
        raise Unusable(f"{STAMP}: is a link; {AGAIN}")
    try:
        recorded = json.loads(path.read_bytes())
        if not (isinstance(recorded, dict)
                and isinstance(recorded.get("archives"), dict)
                and isinstance(recorded.get("files"), dict)):
            raise ValueError("it does not list archives and files")
    except FileNotFoundError:
        raise Unusable(f"{STAMP}: is missing, so nothing says what the prefix was "
                       f"built from; {AGAIN}") from None
    except (OSError, ValueError) as error:
        raise Unusable(f"{STAMP}: cannot be read: {error}; {AGAIN}") from error
    return recorded


def archive_problems(recorded, components):
    """How the archives a prefix was built from differ from the pinned ones."""
    pinned = {fetch.saved_name(record): record["sha256"]
              for _, record in fetch.archives(components)}
    built = recorded["archives"]
    return [f"{STAMP}: the build used {name} with SHA-256 {built.get(name, 'none')}, "
            f"where sources.json now pins {pinned.get(name, 'none')}; {AGAIN}"
            for name in sorted(set(pinned) | set(built))
            if built.get(name) != pinned.get(name)]


def file_problem(recorded, name, path):
    """Why the file at `path` is not the one the build made as `name`, or None."""
    if name not in recorded["files"]:
        return f"{STAMP}: {name} is not one the build made; {AGAIN}"
    if os.path.islink(path):
        wrong = "is not the file the build made, but a link"
    elif not os.path.isfile(path):
        wrong = "is not there, though the build made it"
    elif _sha256(path) != recorded["files"][name]:
        wrong = "is not the file the build made"
    else:
        return None
    return f"{STAMP}: {name} {wrong}; {AGAIN}"


def problems(prefix, components):
    """Why a prefix is not a build of what sources.json pins, as it came out."""
    prefix = Path(prefix)
    try:
        recorded = read(prefix)
        found = archive_problems(recorded, components)
        for name in sorted(set(_built_files(prefix)) | set(recorded["files"])):
            problem = file_problem(recorded, name, prefix / name)
            if problem:
                found.append(problem)
    except Unusable as error:
        return [str(error)]
    except OSError as error:
        return [f"{STAMP}: a built file cannot be read: {error}"]
    return found


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("prefix", type=Path)
    options = parser.parse_args(arguments)
    try:
        lines = [line.split() for line in sys.stdin.read().splitlines()]
        if not lines or any(len(words) != 3 for words in lines):
            raise ValueError("expected a line \"<name> <file> <sha256>\" for each "
                             "archive")
        write(options.prefix, {file: sha256 for _, file, sha256 in lines})
    except (OSError, ValueError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    print(f"stamped {options.prefix}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
