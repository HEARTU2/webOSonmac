#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Put built tools into an app's tools folder.

From a prefix made by scripts/tools/build.sh come the four programs, the libraries
they load, directly or through one another, the firmware, and the python folder
into the tools folder, and the licence texts that sources.json lists into the
licences folder; nothing else is copied. A load of a program or library that does
not start from the loading file yet is rewritten to, if it leads to a library in
the prefix, and each of them is signed ad hoc. Python's files are copied as they
are, never signed again: they must be exactly those that sources.json pins, so
that none was added, removed or changed since the pinned archive was unpacked, and
a compiled one must have a valid signature. Each licence text must be byte for
byte the listed one. COMPONENTS.json records which pinned source each file came
from. The result must also pass check.py's link and privacy checks. If anything
fails, nothing is left in either folder; both have to be new or empty, and neither
inside the other.

usage: scripts/tools/bundle.py <prefix> <tools-folder> <licences-folder>
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

# Found beside this file, however it is started ("python3 -I" would not look here).
sys.path.insert(0, str(Path(__file__).resolve().parent))
import check  # noqa: E402
import fetch  # noqa: E402
import licences  # noqa: E402
import stamp  # noqa: E402


class BundleError(Exception):
    """The tools cannot be bundled, or the bundled ones are not fit to ship."""


# --- what to ship ---------------------------------------------------------

def _require_file(prefix, name, hint=""):
    """A link is not followed: it could bring in a file from anywhere."""
    path = prefix / name
    if os.path.realpath(path) != str(path):
        raise BundleError(f"{name} in {prefix} is a link, or is reached through one")
    if not path.is_file():
        raise BundleError(f"{name} is not a file in {prefix}{hint}")


def _libraries(prefix, name):
    """{load: library's file name} for what a compiled file in the prefix loads
    besides the system's libraries."""
    path = prefix / name
    read = check.library_loads(path)
    if read is None:
        raise BundleError(f"{name} is not a compiled file for {check.PROCESSOR} "
                          "that otool can read")
    libraries = {}
    for load in read[1]:
        if check.is_system(load):
            continue
        word, _, rest = load.partition("/")
        place = f"{path.parent}/{rest}" if word == "@loader_path" else load
        library = prefix / "lib" / os.path.basename(load)
        # Only the very file that the load leads to may take its place.
        if not os.path.isabs(place) or os.path.realpath(place) != str(library):
            raise BundleError(f"{name} loads {load}, which is not a library in "
                              f"{prefix}/lib")
        libraries[load] = library.name
    return libraries


def _select(prefix):
    """Every file to ship, with the libraries it loads; None for firmware."""
    files = {}
    waiting = [f"bin/{name}" for name in check.PROGRAMS]
    while waiting:
        name = waiting.pop(0)
        if name not in files:
            _require_file(prefix, name)
            files[name] = _libraries(prefix, name)
            waiting += [f"lib/{library}" for library in files[name].values()]
    for name in (f"share/qemu/{firmware}" for firmware in check.FIRMWARE):
        _require_file(prefix, name)
        files[name] = None
    return files


def _python_files(prefix):
    """Every file of the prefix's Python. Whether these are the right ones is asked
    of the copies."""
    _require_file(prefix, check.INTERPRETER)

    def unlisted(error):
        raise BundleError(f"{error.filename} cannot be read: {error.strerror}")

    names = []
    for folder, folders, files in os.walk(prefix / "python", onerror=unlisted):
        for name in folders:
            if os.path.islink(os.path.join(folder, name)):
                raise BundleError(f"{os.path.join(folder, name)} is a link")
        folders.sort()
        for name in sorted(files):
            relative = (Path(folder) / name).relative_to(prefix).as_posix()
            _require_file(prefix, relative)
            names.append(relative)
    return names


def _texts(prefix, components):
    """The licence texts to ship, as paths below the prefix's licences folder."""
    names = sorted({f"{name}/{licences.text_name(spec)}"
                    for name, _, spec in licences.listed_texts(components)})
    for name in names:
        _require_file(prefix, f"licences/{name}", f"; {stamp.AGAIN}")
    return names


def _built_from(prefix, components):
    """The prefix's stamp, which must say it was built from what is pinned."""
    try:
        recorded = stamp.read(prefix)
    except stamp.Unusable as error:
        raise BundleError(str(error)) from error
    problems = stamp.archive_problems(recorded, components)
    if problems:
        raise BundleError("\n".join(problems))
    return recorded


def _listing(names, components):
    try:
        return {name: licences.listing_entry(name, components) for name in sorted(names)}
    except ValueError as error:
        raise BundleError(str(error)) from error


# --- writing --------------------------------------------------------------

def _tool(*command):
    reply = subprocess.run([str(word) for word in command], capture_output=True,
                           text=True, errors="replace")
    if reply.returncode != 0:
        raise BundleError(f"{command[0]} failed on {command[-1]}: {reply.stderr.strip()}")


def _relocate(file, name, libraries):
    """Makes a copied file find its libraries from where it is itself."""
    folder = "@loader_path" if name.startswith("lib/") else "@loader_path/../lib"
    changes = []
    for load, library in libraries.items():
        if load != f"{folder}/{library}":
            changes += ["-change", load, f"{folder}/{library}"]
    install_name = check.library_loads(file)[0]
    if install_name and not install_name.startswith("@"):
        changes += ["-id", f"@loader_path/{file.name}"]
    if changes:
        _tool("install_name_tool", *changes, file)


def _copy(prefix, tools, name):
    target = tools / name
    target.parent.mkdir(parents=True, exist_ok=True)
    # The content only: an extended attribute can fail a strict signature check.
    shutil.copyfile(prefix / name, target)
    return target


def _signed(file):
    return subprocess.run(["codesign", "--verify", "--strict", str(file)],
                          capture_output=True).returncode == 0


def _fill(prefix, tools, texts_folder, files, python, texts, listing, components,
          recorded):
    for name, libraries in files.items():
        target = _copy(prefix, tools, name)
        # Asked of the copy, before anything here changes it.
        problem = stamp.file_problem(recorded, name, target)
        if problem:
            raise BundleError(problem)
        target.chmod(0o644 if libraries is None else 0o755)
        if libraries is not None:
            _relocate(target, name, libraries)
    # A changed file needs a new signature: the libraries first, then the programs.
    for folder in ("lib/", "bin/"):
        for name in sorted(files):
            if name.startswith(folder):
                _tool("codesign", "--force", "--sign", "-", tools / name)
    unsigned = []
    for name in python:
        target = _copy(prefix, tools, name)
        compiled = check.is_compiled(target)
        program = compiled or os.stat(prefix / name).st_mode & 0o111
        target.chmod(0o755 if program else 0o644)
        # Apple Silicon runs no unsigned code, and signing here would change the file.
        if compiled and not _signed(target):
            unsigned.append(f"{name}: has no valid signature")
    (tools / licences.LISTING).write_text(json.dumps(listing, indent=2) + "\n")
    for name in texts:
        _copy(prefix / "licences", texts_folder, name).chmod(0o644)
    # Asked of the copies, so the answer is about what ships.
    problems = unsigned + check.python_problems(tools, check.python_component(components))
    problems += licences.text_problems(texts_folder, components)
    for found in (check.link_problems(tools, check.ALLOWED),
                  check.private_problems(tools,
                                         upstream=check.upstream_text(components))):
        problems += [p for p in found if p not in problems]
    if problems:
        raise BundleError("the bundled tools have problems:\n" + "\n".join(problems))


def _empty(folder):
    """Removes what is in a folder. Links are removed, never followed."""
    for entry in folder.iterdir():
        if entry.is_dir() and not entry.is_symlink():
            shutil.rmtree(entry)
        else:
            entry.unlink()


def bundle(prefix, tools, texts_folder, components):
    """Copies the tools in `prefix` into the folder `tools`, and their licence texts
    into `texts_folder`; both must be new or empty. `components` is the list in
    sources.json."""
    prefix = Path(os.path.realpath(prefix))
    folders = (Path(tools), Path(texts_folder))
    first, second = (Path(os.path.realpath(folder)) for folder in folders)
    if first == second or first in second.parents or second in first.parents:
        raise BundleError("the tools and the licence texts need folders apart")
    made = {folder: not os.path.lexists(folder) for folder in folders}
    for folder in folders:
        if not made[folder] and (folder.is_symlink() or not folder.is_dir()
                                 or any(folder.iterdir())):
            raise BundleError(f"{folder} is in use; give an empty or new folder")
    files = _select(prefix)
    python = _python_files(prefix)
    listing = _listing([*files, *python], components)
    recorded = _built_from(prefix, components)
    texts = _texts(prefix, components)
    try:
        for folder in folders:
            folder.mkdir(parents=True, exist_ok=True)
        _fill(prefix, *folders, files, python, texts, listing, components, recorded)
    except BaseException:
        # The folders held nothing before, so all that is in them now is this run's.
        for folder in folders:
            if os.path.isdir(folder):
                _empty(folder)
                if made[folder]:
                    folder.rmdir()
        raise


# --- command --------------------------------------------------------------

def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("prefix", type=Path)
    parser.add_argument("tools", type=Path, metavar="tools-folder")
    parser.add_argument("licences", type=Path, metavar="licences-folder")
    options = parser.parse_args(arguments)
    try:
        bundle(options.prefix, options.tools, options.licences,
               fetch.load(fetch.SOURCES))
    except (BundleError, OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    print(f"bundled the tools into {options.tools}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
