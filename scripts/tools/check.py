#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Prove that built tools can run the guests on a Mac with nothing else installed.

QEMU is asked for every feature the app uses and qemu-img for every disk format.
Every compiled file in the folder must be for Apple Silicon and the oldest
supported macOS, and may load only the system's libraries and the listed ones in
the folder, found relative to itself, so that the folder works wherever it is put.
No file may tell who built it or where; the pinned Python's own files may keep the
text that sources.json pins them with. The python folder must hold, file for file,
what python_runtime.py writes from the pinned archive, and the licences folder the
texts that sources.json lists. The prefix's stamp (stamp.py) must say that its
programs, libraries and firmware are those a build from the pinned archives made.

usage: scripts/tools/check.py <prefix>
"""
import argparse
import hashlib
import os
from pathlib import Path
import pwd
import re
import stat
import subprocess
import sys
import tempfile

# The libraries, besides the system's own, that a bundled file may load: the ones
# the four programs load, directly or through one another. These are shipped.
ALLOWED = {
    "libglib-2.0.0.dylib",
    "libpcre2-8.0.dylib",
    "libintl.8.dylib",
    "libpixman-1.0.dylib",
    "libslirp.0.dylib",
}
MINIMUM = "13.0"
PROCESSOR = "arm64"
SYSTEM = ("/usr/lib/", "/System/Library/")
# Account names that are also words in ordinary program text.
ORDINARY_NAMES = {"admin", "apple", "build", "guest", "mac", "owner", "root", "runner",
                  "test", "user"}

PROGRAMS = ("qemu-system-i386", "qemu-img", "debugfs", "e2fsck")
# The bundled Python, which is not built here: see python_runtime.py.
INTERPRETER = "python/bin/python3"
# What QEMU reads from share/qemu for these guests: the PC's firmware, the display
# adapter's, the interrupt helper's, both network adapters' and the keyboard layout
# the VNC server loads. build.sh copies exactly this list.
FIRMWARE = (
    "bios-256k.bin",
    "vgabios-stdvga.bin",
    "kvmvapic.bin",
    "efi-e1000.rom",
    "efi-pcnet.rom",
    "keymaps/en-us",
)

NETDEVS = ("user",)
AUDIODEVS = ("coreaudio", "wav", "none")
DEVICES = ("usb-tablet", "e1000", "pcnet", "AC97", "VGA")
DISPLAYS = ("cocoa", "none")
# The disk formats qemu-img must read: the app's own two, and the one the SDK
# archives hold their disks in.
FORMATS = ("qcow2", "raw", "vmdk")

MACHO = {bytes.fromhex(magic) for magic in
         ("cffaedfe", "cefaedfe", "feedfacf", "feedface", "cafebabe", "cafebabf")}
LOADS = {"LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB",
         "LC_LOAD_UPWARD_DYLIB", "LC_LAZY_LOAD_DYLIB"}
# How a load or a search path says "relative to a loading file".
BESIDE = ("@loader_path", "@executable_path")
# A program's code says where it starts. That of a library, or of a loadable module
# such as Python's extensions, does not: a program loads it.
STARTS = {"LC_MAIN", "LC_UNIXTHREAD"}
# What is private whoever wrote it, unlike the builder's own home and name.
GENERIC = ("a path under /Users", "an encoded path under /Users")


# --- features -------------------------------------------------------------

def _run(command, **options):
    return subprocess.run(command, capture_output=True, text=True, errors="replace",
                          timeout=60, **options)


def _listed(qemu, option):
    """The lines QEMU prints for `option help`."""
    # As the app starts it: without a configuration file from beside it.
    reply = _run([str(qemu), "-no-user-config", option, "help"])
    return [line.strip() for line in reply.stdout.splitlines()]


def _refusal(qemu, options):
    """Why a paused machine does not start with these options, or None if it does."""
    command = [str(qemu), "-no-user-config", "-machine", "pc", "-nodefaults",
               "-display", "none", "-S", "-qmp", "stdio", *options]
    try:
        reply = _run(command, input='{"execute": "qmp_capabilities"}\n{"execute": "quit"}\n')
    except subprocess.TimeoutExpired:
        return "no answer within a minute"
    if reply.returncode == 0 and '"return"' in reply.stdout:
        return None
    said = [line for line in reply.stderr.splitlines() if line.strip()]
    return said[-1] if said else f"it left with status {reply.returncode} without answering"


def feature_problems(qemu):
    """What the app needs from QEMU and this one does not offer."""
    try:
        netdevs = set(_listed(qemu, "-netdev"))
        audiodevs = set(_listed(qemu, "-audiodev"))
        displays = set(_listed(qemu, "-display"))
        devices = {found.group(1) for line in _listed(qemu, "-device")
                   if (found := re.match(r'name "([^"]+)"', line))}
    except (OSError, subprocess.SubprocessError) as error:
        return [f"{qemu} cannot be run: {error}"]
    problems = [f"{kind} {name} is missing"
                for kind, wanted, offered in (("netdev", NETDEVS, netdevs),
                                              ("audiodev", AUDIODEVS, audiodevs),
                                              ("device", DEVICES, devices),
                                              ("display", DISPLAYS, displays))
                for name in wanted if name not in offered]
    # Short paths: the name of a local socket may not exceed about 100 characters.
    with tempfile.TemporaryDirectory(prefix="qc", dir="/tmp") as folder:
        for options in (
                ["-netdev", f"user,id=n,hostfwd=unix:{folder}/a-:1,"
                            "guestfwd=tcp:10.0.2.100:80-cmd:/usr/bin/true"],
                ["-vnc", f"unix:{folder}/v"]):
            reason = _refusal(qemu, options)
            if reason:
                problems.append(f"{' '.join(options)} is not accepted: {reason}")
    return problems


def image_problems(qemu_img):
    """The disk formats the app uses that this qemu-img does not know. It would
    take a disk in such a format for a raw one, and convert it without complaint."""
    try:
        reply = _run([str(qemu_img), "--help"])
    except (OSError, subprocess.SubprocessError) as error:
        return [f"{qemu_img} cannot be run: {error}"]
    # The names are on the indented lines after this heading.
    listing = reply.stdout.partition("Supported image formats:")[2].lstrip("\n")
    formats = set()
    for line in listing.splitlines():
        if not line.startswith(" "):
            break
        formats.update(line.split())
    return [f"image format {name} is missing" for name in FORMATS if name not in formats]


# --- files ----------------------------------------------------------------

def _kind(path):
    """The mode of a file or link itself. Raises OSError if it cannot be asked
    about, as in a folder that may be listed but not entered; newer Pythons'
    Path.is_file() and is_symlink() just answer "no" then."""
    return os.lstat(path).st_mode


def _entries(root, problems):
    """Every file and link in the folder, in order. A folder that cannot be listed
    is added to the problems: what is in it has not been looked at."""
    def unlisted(error):
        where = Path(error.filename).relative_to(root)
        problems.append(f"{where}: cannot be read: {error.strerror}")

    for folder, folders, files in os.walk(root, onerror=unlisted):
        folders.sort()
        links = [name for name in folders if os.path.islink(os.path.join(folder, name))]
        for name in sorted(files + links):
            yield Path(folder) / name


# --- loaded libraries -----------------------------------------------------

def is_compiled(path):
    with open(path, "rb") as file:
        return file.read(4) in MACHO


def _architectures(path):
    """The processors a compiled file holds code for, or None if that cannot be told."""
    reply = _run(["lipo", "-archs", str(path)])
    return reply.stdout.split() if reply.returncode == 0 else None


def _commands(path, architecture):
    """Each load command of a compiled file's code for one processor, as
    {field: value}. None if the file cannot be read."""
    reply = _run(["otool", "-arch", architecture, "-l", str(path)])
    if reply.returncode != 0:
        return None
    commands = []
    for line in reply.stdout.splitlines():
        words = line.split(None, 1)
        if line.startswith("Load command"):
            commands.append({})
        elif commands and len(words) == 2:
            # "name /a path (offset 24)" ends with a note that is not part of it.
            value = re.sub(r" \(offset \d+\)$", "", words[1].strip())
            commands[-1].setdefault(words[0], value)
    return commands or None


def library_loads(path):
    """A compiled file's install name (None for a program) and the libraries it
    loads, as written in its code for the app's processor. None if that code cannot
    be read."""
    commands = _commands(path, PROCESSOR)
    if commands is None:
        return None
    names = [c["name"] for c in commands
             if c.get("cmd") == "LC_ID_DYLIB" and "name" in c]
    loads = [c["name"] for c in commands if c.get("cmd") in LOADS and "name" in c]
    return (names[0] if names else None), loads


def _version(text):
    numbers = [int(part) for part in text.split(".")]
    return tuple(numbers + [0] * (3 - len(numbers)))


def _inside(path, root):
    resolved = Path(os.path.realpath(path))
    return resolved == root or root in resolved.parents


def _follow(folder, relative, root):
    """Where a relative path from a folder inside the root leads, or None if it
    leaves the root on the way, even to come back: that only works while the
    folders around the root keep their names."""
    parts = list(folder.relative_to(root).parts)
    for part in relative.split("/"):
        if part == "..":
            if not parts:
                return None
            parts.pop()
        elif part not in ("", "."):
            parts.append(part)
    # The system takes ".." after following links, so that is checked as well.
    place = f"{folder}/{relative}"
    return place if _inside(place, root) else None


def is_system(path):
    """Whether a load or search path names a place that macOS itself provides."""
    return os.path.normpath(path).startswith(SYSTEM)


def _starts_beside(path):
    """The word a relative path starts with, and the rest of it; or None, None."""
    word, _, rest = path.partition("/")
    return (word, rest) if word in BESIDE else (None, None)


def _load_problem(load, file, loaded, rpaths, root, allowed):
    """Why this file may not load `load`, or None if it may."""
    if load.startswith("/"):
        return None if is_system(load) else f"loads {load} by an absolute path"
    if load.startswith("@rpath/"):
        candidates = [rpath + load[len("@rpath"):] for rpath in rpaths]
    else:
        candidates = [load]
    for candidate in candidates:
        word, rest = _starts_beside(candidate)
        if word is None:
            continue  # not relative: reported here, or as a search path
        if word == "@executable_path" and loaded:
            return f"loads {load}, which depends on the program that loads this file"
        place = _follow(file.parent, rest, root)
        # The first place that holds the file is the one the system would use.
        if place and os.path.isfile(place):
            if os.path.basename(load) in allowed:
                return None
            return f"loads {load}, which is not on the list of allowed libraries"
    return f"loads {load}, which is not a file inside the folder"


def _slice_problems(commands, file, root, allowed):
    """What is wrong with a compiled file's code for one processor."""
    problems = []
    minimums = []
    for command in commands:
        kind = command.get("cmd", "")
        if kind == "LC_BUILD_VERSION":
            if command.get("platform", "").lower() not in ("1", "macos"):
                problems.append(f"is built for platform {command.get('platform')}, "
                                "not for macOS")
            elif "minos" in command:
                minimums.append(command["minos"])
        elif kind == "LC_VERSION_MIN_MACOSX" and "version" in command:
            minimums.append(command["version"])
        elif kind.startswith("LC_VERSION_MIN_"):
            problems.append(f"is built with {kind}, not for macOS")
    if not minimums:
        problems.append("states no minimum macOS version")
    problems += [f"needs macOS {minimum}, newer than {MINIMUM}"
                 for minimum in minimums if _version(minimum) > _version(MINIMUM)]

    loaded = not any(command.get("cmd") in STARTS for command in commands)
    rpaths = [c["path"] for c in commands if c.get("cmd") == "LC_RPATH" and "path" in c]
    for command in commands:
        kind, name = command.get("cmd"), command.get("name")
        if kind in LOADS and name:
            problem = _load_problem(name, file, loaded, rpaths, root, allowed)
            if problem:
                problems.append(problem)
        elif kind == "LC_ID_DYLIB" and name:
            if not name.startswith(tuple(w + "/" for w in ("@rpath", *BESIDE))):
                problems.append(f"has the install name {name}, which is not relative")
    for rpath in rpaths:
        if rpath.startswith("/") and is_system(rpath + "/"):
            continue
        word, rest = _starts_beside(rpath)
        if word == "@executable_path" and loaded:
            problems.append(f"searches {rpath}, which depends on the program that "
                            "loads this file")
        elif word is None or _follow(file.parent, rest, root) is None:
            problems.append(f"searches {rpath}, which is not a folder inside this one "
                            "named relative to the file")
    return problems


def _file_problems(file, root, allowed):
    architectures = _architectures(file)
    if architectures is None:
        return ["cannot be read by lipo"]
    problems = []
    if PROCESSOR not in architectures:
        problems.append(f"is not built for {PROCESSOR}")
    problems += [f"holds code for {other}; only {PROCESSOR} is wanted"
                 for other in architectures if other != PROCESSOR]
    # Each processor's code states its own needs; one must not speak for another.
    for architecture in architectures:
        commands = _commands(file, architecture)
        which = "" if architectures == [PROCESSOR] else f"{architecture}: "
        found = (["cannot be read by otool"] if commands is None
                 else _slice_problems(commands, file, root, allowed))
        problems += [which + problem for problem in dict.fromkeys(found)]
    return problems


def _link_problem(path, root):
    target = os.readlink(path)
    if os.path.isabs(target):
        return f"is an absolute link to {target}"
    if _follow(path.parent, target, root) is None:
        return f"is a link to {target}, outside the folder"
    if not os.path.exists(path):
        return f"is a link to {target}, which is not there"
    return None


def link_problems(root, allowed):
    """Everything in the folder that would not work on another Mac, or elsewhere on
    this one: loads of libraries that are neither the system's nor an allowed one
    inside the folder, found relative to the loading file; install names, search
    paths and links that are absolute; other processors or systems; a newer macOS;
    and whatever could not be looked at."""
    root = Path(os.path.realpath(root))
    if not root.is_dir():
        return [f"{root} is not a folder"]
    problems = []
    for path in _entries(root, problems):
        where = path.relative_to(root)
        try:
            kind = _kind(path)
            if stat.S_ISLNK(kind):
                problem = _link_problem(path, root)
                found = [problem] if problem else []
            elif stat.S_ISREG(kind) and is_compiled(path):
                found = _file_problems(path, root, allowed)
            else:
                found = []
        except OSError as error:
            found = [f"cannot be read: {error.strerror}"]
        problems += [f"{where}: {problem}" for problem in found]
    return problems


# --- the bundled Python ---------------------------------------------------

def python_component(components):
    """Python's entry in sources.json, or an empty one if it has none."""
    return next((c for c in components if c["name"] == "python"), {})


def _tree_pin(hashes):
    """What sources.json says of a folder holding {file: SHA-256}: how many files,
    and one sum over each one's name and content."""
    total = hashlib.sha256()
    for name in sorted(hashes):
        # A name holds no zero byte and a sum has one length: no two lists look alike.
        total.update(os.fsencode(name) + b"\0" + hashes[name].encode() + b"\n")
    return {"files": len(hashes), "sha256": total.hexdigest()}


def python_problems(root, component):
    """Why <root>/python is not, file for file, what unpacking the pinned archive
    writes, as `component`, Python's entry in sources.json, pins it under
    "unpacked". The archive is not needed. Folders without files count for nothing."""
    pin = component.get("unpacked")
    if not pin:
        return ["python: sources.json does not pin what it has to hold"]
    root = Path(os.path.realpath(root))
    folder = root / "python"
    try:
        if not stat.S_ISDIR(_kind(folder)):
            return ["python: is not a folder"]
    except OSError as error:
        return [f"python: cannot be read: {error.strerror}"]
    unlisted, problems, hashes = [], [], {}
    for path in _entries(folder, unlisted):
        where = path.relative_to(root).as_posix()
        try:
            kind = _kind(path)
            if stat.S_ISLNK(kind):
                problems.append(f"{where}: is a link")
            elif not stat.S_ISREG(kind):
                problems.append(f"{where}: is not an ordinary file")
            else:
                hashes[where] = hashlib.sha256(path.read_bytes()).hexdigest()
        except OSError as error:
            problems.append(f"{where}: cannot be read: {error.strerror}")
    problems = [f"python/{problem}" for problem in unlisted] + problems
    found = _tree_pin(hashes)
    # With something not looked at, the sum could not be right in any case.
    if not problems and found != pin:
        problems.append(
            f"python: is not the pinned Python: {found['files']} files with the sum "
            f"{found['sha256']}, where sources.json pins {pin.get('files')} with "
            f"{pin.get('sha256')}. Files were added, removed or changed; unpack it "
            "afresh with python_runtime.py")
    return problems


# --- what tells who built it ----------------------------------------------

def _private_patterns(names, homes):
    """(what it is, pattern) for everything a published file must not contain."""
    patterns = list(zip(GENERIC, (re.escape(b"/Users/"), re.escape(b"-Users-"))))
    for home in homes:
        # "/" or "/tmp" as a home folder says nothing about anyone.
        if len(Path(home).parts) < 3 or home.endswith("/var/empty"):
            continue
        patterns.append(("the home folder's path", re.escape(os.fsencode(home))))
        # Tools that make one name out of a path put dashes for its other characters.
        for encoded in {home.replace("/", "-"), re.sub(r"[^A-Za-z0-9]", "-", home)}:
            patterns.append(("the home folder's path, encoded",
                             re.escape(os.fsencode(encoded))))
    for name in names:
        word = re.escape(os.fsencode(name))
        if len(name) < 4 or name.lower() in ORDINARY_NAMES:
            # As a word it is everywhere, with dashes too ("name-owner-changed"),
            # so only a folder of that name or an address counts. The encoded
            # forms of paths are looked for above.
            pattern = (rb"/" + word + rb"(?=[/\x00]|\Z)|"
                       rb"(?<![A-Za-z0-9_>-])" + word + rb"@[A-Za-z0-9]")
        else:
            pattern = rb"(?<![A-Za-z0-9])" + word + rb"(?![A-Za-z0-9])"
        patterns.append(("the account name", pattern))
    return [(what, re.compile(pattern)) for what, pattern in patterns]


def upstream_text(components):
    """{file: SHA-256} of the files that sources.json says hold a path under /Users
    as the pinned Python archive has them. Only Python's own files can be listed."""
    return {name: digest for component in components if component["name"] == "python"
            for name, digest in component.get("upstream_text", {}).items()
            if name.startswith("python/")}


def private_problems(root, names=None, homes=None, upstream=None):
    """Every file, file name and link in the folder that holds a path under /Users,
    a home folder or an account name, as it is or encoded. All bytes are read.
    Without `names` and `homes`, those of whoever runs this are looked for.

    `upstream` is {file: SHA-256}: in such a file, while it is the very same, a
    path under /Users is upstream's text. A home folder or account name looked for
    is reported there too."""
    root = Path(os.path.realpath(root))
    if not root.is_dir():
        return [f"{root} is not a folder"]
    account = pwd.getpwuid(os.getuid())
    if names is None:
        names = [account.pw_name]
    if homes is None:
        homes = sorted({account.pw_dir, os.environ.get("HOME") or account.pw_dir})
    patterns = _private_patterns(names, homes)
    problems = []
    for path in _entries(root, problems):
        where = path.relative_to(root)
        try:
            kind = _kind(path)
            if stat.S_ISLNK(kind):
                content = os.fsencode(os.readlink(path))
            elif stat.S_ISREG(kind):
                content = path.read_bytes()
            else:
                continue
        except OSError as error:
            problems.append(f"{where}: cannot be read: {error.strerror}")
            continue
        pinned = (upstream is not None and stat.S_ISREG(kind)
                  and upstream.get(where.as_posix()) == hashlib.sha256(content).hexdigest())
        found = {}
        for what, pattern in patterns:
            texts = [b"/" + os.fsencode(where)]
            if not (pinned and what in GENERIC):
                texts.append(content)
            for text in texts:
                match = pattern.search(text)
                if match:
                    found.setdefault(what, match.start())
        problems += [f"{where}: contains {what} (byte {at})" for what, at in found.items()]
    return problems


# --- command --------------------------------------------------------------

def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("prefix", type=Path)
    prefix = parser.parse_args(arguments).prefix
    # Found beside this file, however it is started ("python3 -I" would not look here).
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import fetch
    import licences
    import stamp
    components = fetch.load(fetch.SOURCES)
    pins = upstream_text(components)
    problems = [f"{name} is missing or not a program"
                for name in [*(f"bin/{program}" for program in PROGRAMS), INTERPRETER]
                if not os.access(prefix / name, os.X_OK)]
    problems += [f"share/qemu/{name} is missing" for name in FIRMWARE
                 if not (prefix / "share" / "qemu" / name).is_file()]
    qemu = prefix.resolve() / "bin" / "qemu-system-i386"
    if os.access(qemu, os.X_OK):
        problems += feature_problems(qemu)
    qemu_img = prefix.resolve() / "bin" / "qemu-img"
    if os.access(qemu_img, os.X_OK):
        problems += image_problems(qemu_img)
    # The walks all report what they cannot read; once is enough.
    for found in (link_problems(prefix, ALLOWED),
                  private_problems(prefix, upstream=pins),
                  python_problems(prefix, python_component(components)),
                  licences.text_problems(prefix / "licences", components),
                  stamp.problems(prefix, components)):
        problems += [p for p in found if p not in problems]
    for problem in problems:
        print(f"PROBLEM {problem}")
    if problems:
        return 1
    print(f"no problems: {prefix}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
