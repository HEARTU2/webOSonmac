#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Take from the pinned Python archive what an app carries.

The archive has to be the one pinned in sources.json. Only the files that are kept
are written, into <prefix>/python: the interpreter, under the name the app starts,
and the standard library with its licence, without its tests, its editor and
graphical toolkit, the installer of packages and pip, caches, and what only serves
to build against Python. No link is made and no file's content is changed.

The folder appears only once all of it is written and is what sources.json pins
under "unpacked", which bundle.py and check.py compare it with later. When the
archive or this selection changes, the refusal tells the new count and sum.

usage: scripts/tools/python_runtime.py <archive> <prefix>
"""
import argparse
import hashlib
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

# Left out of the standard library, with everything in them. "turtle" and
# "turtledemo" draw with the toolkit, and "config-..." serves builds.
LEFT_OUT = ("test", "idlelib", "tkinter", "turtle.py", "turtledemo", "ensurepip")


class Unusable(Exception):
    """The archive cannot give the app its Python."""


def kept_as(name, series):
    """Where in a prefix a file of the archive goes, or None if it is left out."""
    if name == f"python/bin/python{series}":
        return check.INTERPRETER
    library = f"python/lib/python{series}/"
    if not name.startswith(library):
        return None  # headers, documents, other programs, libraries for embedding
    parts = name[len(library):].split("/")
    if ("__pycache__" in parts or parts[0] in LEFT_OUT or parts[0].startswith("config-")
            # Installed packages: the archive's only one is pip.
            or (parts[0] == "site-packages" and parts[1:] != ["README.txt"])
            or (parts[0] == "lib-dynload" and parts[-1].startswith("_tkinter."))):
        return None
    return name


def _write(archive, member, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    content = archive.extractfile(member).read()
    with open(target, "xb") as output:  # never over, or through, what is there
        output.write(content)
    target.chmod(0o755 if member.mode & 0o111 else 0o644)
    return hashlib.sha256(content).hexdigest()


def _extract(file, folder, series):
    """Writes the kept files of the open archive under `folder`; {name: SHA-256}."""
    written = {}
    with tarfile.open(fileobj=file, mode="r:gz") as tar:
        for member in tar:
            name = kept_as(member.name, series)
            if name is None or member.isdir():
                continue
            if any(part in ("", ".", "..") for part in member.name.split("/")):
                raise Unusable(f"the archive names a file {member.name}")
            if not member.isreg():
                raise Unusable(f"{member.name} in the archive is not an ordinary file")
            written[name] = _write(tar, member, folder / name)
    return written


def _verify(folder, written, series, component):
    """Refuses what was written under `folder` unless it is what is pinned."""
    for needed in (f"python/bin/python{series}", f"python/lib/python{series}/LICENSE.txt"):
        if kept_as(needed, series) not in written:
            raise Unusable(f"the archive holds no {needed}")
    for name, pinned in check.upstream_text([component]).items():
        if written.get(name) != pinned:
            raise Unusable(f"sources.json pins text of {name} that the archive "
                           "does not have")
    problems = check.python_problems(folder, component)
    if problems:
        raise Unusable("\n".join(problems))


def unpack(archive, prefix, component):
    """Writes into <prefix>/python, which must not be there yet, what the app
    carries of `archive`. `component` is Python's entry in sources.json. If
    anything fails, no python folder is made."""
    prefix = Path(prefix)
    python = prefix / "python"
    series = ".".join(component["version"].split("+")[0].split(".")[:2])
    # Checked and unpacked through one open file: what was checked is what is used.
    with open(archive, "rb") as file:
        digest = hashlib.sha256()
        while block := file.read(1 << 20):
            digest.update(block)
        if digest.hexdigest() != component["sha256"]:
            raise Unusable(f"{archive} is not the pinned Python archive: "
                           f"SHA-256 {digest.hexdigest()}")
        if os.path.lexists(python):
            raise Unusable(f"{python} is there already")
        file.seek(0)
        prefix.mkdir(parents=True, exist_ok=True)
        # Unpacked aside, in a folder of this run's own, and moved into place only
        # when it is complete and right.
        aside = Path(tempfile.mkdtemp(prefix=".python-", dir=prefix))
        try:
            written = _extract(file, aside, series)
            _verify(aside, written, series, component)
            os.rename(aside / "python", python)
        finally:
            shutil.rmtree(aside)


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("archive", type=Path)
    parser.add_argument("prefix", type=Path)
    options = parser.parse_args(arguments)
    try:
        pins = {component["name"]: component for component in fetch.load(fetch.SOURCES)}
        unpack(options.archive, options.prefix, pins["python"])
    except (Unusable, OSError, ValueError, KeyError, tarfile.TarError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    print(f"unpacked Python into {options.prefix / 'python'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
