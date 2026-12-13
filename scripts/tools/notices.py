#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Gather the copyright and permission notices of the source files in the tools.

Permissive licences ask for their notices to travel with the programs, and many
stand only in the files themselves. For each component that sources.json gives
collected notices, this reads
  "build": the files of its own source and build folders that the compiler
           recorded as read while it was built (ninja's log, or the dependency
           files that -MD and automake leave); or
  "folders", "except": source folders of the QEMU archive, for the firmware, which
           QEMU ships already built.
A file is taken if it states permissive terms, or a copyright without GPL or LGPL
terms. Its comments that speak of copyright, permission or licence are copied;
each different comment is given once, after the files that hold it. The text
depends only on the sources and on which of them were read, so sources.json pins
it, and it is written into <prefix>/licences/<name>/.

usage: scripts/tools/notices.py <work-folder> <prefix>
<work-folder> is the one build.sh built in, after everything is built.
"""
import argparse
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys

# Found beside this file, however it is started ("python3 -I" would not look here).
sys.path.insert(0, str(Path(__file__).resolve().parent))
import fetch  # noqa: E402

# What in a firmware source folder is source of the firmware.
CODE = {".c", ".h", ".s", ".S", ".m", ".inc", ".ld", ".lds", ".asm", ".y", ".l"}
ASSEMBLY = {".s", ".S"}
OBJECTS = {".o", ".lo"}
RECORDS = {".d", ".Plo", ".Po"}
RULE = "=" * 72

# A comment, or a string or character, which may hold what looks like one.
COMMENT = r"(?P<comment>/\*.*?(?:\*/|\Z)|//[^\n]*)"
STRING = r"\"(?:\\.|[^\"\\\n])*\"?|'(?:\\.|[^'\\\n])*'?"
IN_C = re.compile(f"{COMMENT}|{STRING}", re.S)
# Assemblers also take a line that begins with "#" for a comment.
IN_ASSEMBLY = re.compile(r"(?P<hash>^[ \t]*#(?=[ \t#]|$)[^\n]*)|"
                         f"{COMMENT}|{STRING}", re.S | re.M)


def _either(*patterns):
    return re.compile("|".join(patterns), re.I)


# Of a comment's words: whether it speaks of rights at all,
NOTICE = _either(
    "copyright", "\N{COPYRIGHT SIGN}", r"\(c\) ?(19|20)\d\d", "licen[cs]",
    "permission (is|to)", "redistribut", "public domain", r"\b[al]?gpl",
    "all rights reserved", "warrant")
# whether it states terms that ask for little more than the notice itself,
PERMISSIVE = _either(
    "permission is (hereby )?(granted|given)",
    "permission to (use|copy|modify|distribute|reproduce)",
    "redistribution and use", "redistributions (of|in) (source|binary)",
    "without fee", "public[- ]domain", r"apache[- ]?2", r"\bafl\b", "academic free",
    "disclaims copyright",
    "copyright (is )?(abandoned|disclaimed)",
    r"\b(bsd|mit|isc|x11|zlib|apache|expat)([- ]style)?( open source)? licen[cs]e",
    r"licen[cs]ed? under (the |a |an )?(\w+ )?(bsd|mit|isc|x11|zlib|apache)\b",
    r"spdx-license-identifier:.{0,80}?\b(mit|bsd|isc|apache|zlib|hpnd|0bsd|x11|cc0|"
    r"unlicense|blessing|ntp|curl|libtiff|bzip2|unicode|public-domain)",
    "freely (be )?(copied|distributed|used|redistributed|reproduced?)",
    "without (any )?restriction")
# and whether it names the GPL or the LGPL.
COPYLEFT = _either("gnu (lesser |library )?(general )?public licen[cs]e",
                   r"\b[al]?gpl(v?[0-9])?")


class Unusable(Exception):
    """The notices cannot be gathered, or are not the listed ones."""


# --- comments -------------------------------------------------------------

def comments(text, assembly=False):
    """The comments of a source file. Those that follow one another with no empty
    line between them are one."""
    found = []
    for match in (IN_ASSEMBLY if assembly else IN_C).finditer(text):
        if match.lastgroup is None:
            continue  # a string
        start, end = match.span()
        if found:
            between = text[found[-1][1]:start]
            if not between.strip() and between.count("\n") <= 1:
                found[-1][1] = end
                continue
        found.append([start, end])
    return ["\n".join(line.rstrip() for line in text[start:end].split("\n")).rstrip()
            for start, end in found]


def _words(comment):
    """A comment's words, without what marks it as one or how it is laid out."""
    lines = (re.sub(r"^\s*(//+|/\*+|\*+(?!/)|#+|;+)", " ", line)
             for line in comment.split("\n"))
    return " ".join(" ".join(lines).replace("*/", " ").replace("/*", " ").split())


def _notices(path):
    """[(words, comment)] of a file whose notices are taken, or [] of one under GPL
    or LGPL terms only and of one without notices."""
    content = path.read_bytes()
    try:
        text = content.decode("utf-8")
    except UnicodeDecodeError:
        text = content.decode("latin-1")  # every byte is a letter there
    text = text.replace("\r\n", "\n")
    found = [(_words(comment), comment)
             for comment in comments(text, path.suffix in ASSEMBLY)]
    found = [(words, comment) for words, comment in found if NOTICE.search(words)]
    said = " ".join(words for words, _ in found)
    if not PERMISSIVE.search(said) and COPYLEFT.search(said):
        return []
    return found


# --- what a build read ----------------------------------------------------

def ninja_records(text):
    """[(object, [files read])] from what `ninja -t deps` prints."""
    records = []
    for line in text.splitlines():
        if line.startswith((" ", "\t")):
            records[-1][1].append(line.strip())
        elif ": #deps " in line:
            records.append((line.rsplit(": #deps ", 1)[0], []))
    return records


def make_records(text):
    """[(object, [files read])] from a dependency file in make's form."""
    records = []
    for line in re.sub(r"\\\r?\n", " ", text).splitlines():
        target, colon, read = line.partition(":")
        target = target.strip()
        # The rules without anything read are the ones -MP adds for headers. The
        # target may be a program: a one-step build of it names the record so.
        if colon and not line.startswith(("#", "\t")) and read.split():
            records.append((target, read.split()))
    return records


def _resolve(record, folders):
    """A record's paths in full. They are relative to the folder the compiler ran
    in: the first of `folders` that holds all of them."""
    target, read = record
    for folder in folders:
        paths = [Path(os.path.realpath(os.path.join(folder, name))) for name in read]
        if all(path.is_file() for path in paths):
            return Path(os.path.realpath(os.path.join(folder, target))), paths
    missing = [name for name in read
               if not any(os.path.isfile(os.path.join(f, name)) for f in folders)]
    raise Unusable(f"{target} was compiled from files that are not there: "
                   f"{', '.join(missing or read)}")


def _read_while_building(build):
    """Every file a compiler read in a build folder. Each object there must have a
    record, so that nothing compiled goes unseen."""
    records = []
    if (build / ".ninja_deps").is_file():
        reply = subprocess.run(["ninja", "-C", str(build), "-t", "deps"],
                               capture_output=True, text=True)
        if reply.returncode != 0:
            raise Unusable(f"ninja cannot tell what {build} read: {reply.stderr}")
        records = [_resolve(record, [build])
                   for record in ninja_records(reply.stdout)]
    objects = []
    for folder, folders, files in os.walk(build):
        folders.sort()
        for name in sorted(files):
            path = Path(folder) / name
            if path.is_symlink():
                continue
            if path.suffix in OBJECTS:
                objects.append(path)
            elif path.suffix in RECORDS and "conftest" not in path.name:
                # (configure's trial compiles leave records of files it removed)
                above = [path.parent, *path.parent.parents]
                folders_up = above[:above.index(build) + 1]
                records += [_resolve(record, folders_up) for record in
                            make_records(path.read_text(errors="surrogateescape"))]
    recorded = {target.with_suffix("") for target, _ in records}
    for path in objects:
        # libtool keeps the object of "x.lo" as ".libs/x.o", and a record may be
        # of either.
        stands_for = [path.with_suffix("")]
        if path.parent.name == ".libs":
            stands_for.append(path.parent.parent / path.stem)
        elif path.suffix == ".lo":
            stands_for.append(path.parent / ".libs" / path.stem)
        if not recorded.intersection(stands_for):
            raise Unusable(f"{path}: there is no record of what it was compiled from")
    if not records:
        raise Unusable(f"there is no record of what was compiled in {build}")
    return {path for _, read in records for path in read}


def _compiled_files(work, name):
    """{name in the text: file} for what a component's own build read of its source
    and build folders. The system's headers and other components' are theirs."""
    source = work / "src" / name
    build = work / "build" / name
    files = {}
    for path in _read_while_building(build):
        for folder, start in ((source, ""), (build, "build/")):
            if folder in path.parents:
                files[start + path.relative_to(folder).as_posix()] = path
    return files


def _folder_files(source, spec):
    """{name in the text: file} for the listed source folders and files. What is
    listed itself is read even in a folder that is left out."""
    left_out = [source / name for name in spec.get("except", [])]
    files = {}
    for name in spec["folders"]:
        path = source / name
        if path.is_file():
            files[name] = path
            continue
        if not path.is_dir():
            raise Unusable(f"there is no {name} in {source}")
        inside = [out for out in left_out if path in out.parents]
        for found in path.rglob("*"):
            if (found.suffix in CODE and found.is_file() and not found.is_symlink()
                    and not any(out == found or out in found.parents
                                for out in inside)):
                files[found.relative_to(source).as_posix()] = found
    return files


# --- the text -------------------------------------------------------------

def text(work, name, version, spec):
    """The collected notices of one component, from what is in the work folder."""
    work = Path(os.path.realpath(work))
    if "build" in spec:
        files = _compiled_files(work, spec["build"])
        origin = "the source files that this build of it read"
    else:
        files = _folder_files(work / "src" / "qemu", spec)
        origin = ("the source folders in the QEMU archive of the firmware, which is "
                  "shipped as QEMU built it:\n  " + ", ".join(spec["folders"]))
        if spec.get("except"):
            origin += "\n  without " + ", ".join(spec["except"])
    # {words: [comment as it first stands, files]}, in the order of the files.
    notices = {}
    for label in sorted(files):
        for words, comment in _notices(files[label]):
            # A generated file may name the folder it was made in.
            comment = comment.replace(str(work), "<work>")
            kept = notices.setdefault(words.replace(str(work), "<work>"), [comment, []])
            if label not in kept[1]:
                kept[1].append(label)
    parts = [f"Copyright and permission notices from the source files of {name} "
             f"{version}\n\n"
             f"Gathered by scripts/tools/notices.py from {origin}.\n"
             "A file is taken if it states permissive terms, or a copyright without "
             "GPL or\nLGPL terms. Its comments that speak of copyright, permission or "
             "licence are\ncopied as they stand, and each different one is given once, "
             "after the files\nthat hold it. Files under GPL or LGPL terms only are "
             "left to the licence texts\nbeside this one; their notices are in the "
             "released sources.\n"]
    parts += [f"{RULE}\n" + "".join(f"{label}\n" for label in labels)
              + f"\n{comment}\n" for comment, labels in notices.values()]
    return "\n".join(parts)


def write(work, prefix, components):
    """Writes into <prefix>/licences the collected notices that the components
    list. All are written, and then refused if any is not the listed text."""
    wrong = []
    for entry in fetch.entries(components):
        for spec in (spec for source in entry["sources"]
                     for spec in source.get("licence_files", []) if "notices" in spec):
            content = text(work, entry["name"], entry["version"], spec).encode()
            target = Path(prefix) / "licences" / entry["name"] / spec["notices"]
            if target.name != spec["notices"]:
                raise Unusable(f"{spec['notices']!r} is no usable name for a file")
            target.parent.mkdir(parents=True, exist_ok=True)
            with open(target, "xb") as output:
                output.write(content)
            target.chmod(0o644)
            found = hashlib.sha256(content).hexdigest()
            if found != spec["sha256"]:
                wrong.append(f"{entry['name']}: {spec['notices']} has SHA-256 {found}, "
                             f"where sources.json lists {spec['sha256']}")
    if wrong:
        raise Unusable("the collected notices are not the listed ones. Compare them "
                       "with the last ones, and list their sums if they are right:\n"
                       + "\n".join(wrong))


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("work", type=Path, metavar="work-folder")
    parser.add_argument("prefix", type=Path)
    options = parser.parse_args(arguments)
    try:
        write(options.work, options.prefix, fetch.load(fetch.SOURCES))
    except (Unusable, OSError, ValueError, KeyError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    print(f"wrote the collected notices into {options.prefix / 'licences'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
