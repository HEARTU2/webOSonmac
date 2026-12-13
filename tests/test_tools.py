# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Tests for the scripts that make and prove the bundled tools. Downloads come
only from a server on this computer, and no guest is booted.

The tests of the real Python runtime and of the real licence texts need the pinned
archives: set WEBOS_TOOL_SOURCES to the folder that scripts/tools/fetch.py filled.
Without it they are skipped."""
import contextlib
import fnmatch
import hashlib
import http.server
import io
import json
import os
from pathlib import Path
import plistlib
import pwd
import re
import runpy
import shutil
import subprocess
import sys
import tarfile
import tempfile
import textwrap
import threading
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "tools"))
import bundle  # noqa: E402
import check  # noqa: E402
import fetch  # noqa: E402
import licences  # noqa: E402
import notices  # noqa: E402
import stamp  # noqa: E402
import python_runtime  # noqa: E402

SOURCES = ROOT / "scripts" / "tools" / "sources.json"
LIVE_RUNNER = ROOT / "tests" / "live" / "run.sh"
ARCHIVES = ("webOS.2.2.4.480x800.ova", "webOS.3.0.5.676.Touchpad.ova",
            "SDK 1.4.5.465.vmdk.zip")
TOOL_SOURCES = os.environ.get("WEBOS_TOOL_SOURCES")
# What tests/live/run.sh --bundled wants in the folder of tools the app will carry.
CARRIED_TOOLS = ("bin/qemu-system-i386", "bin/qemu-img", "bin/debugfs", "bin/e2fsck",
                 "python/bin/python3")

# A small stand-in for each kind of file of the bundled Python.
PYTHON_PROGRAM = "python/bin/python3"
PYTHON_MODULE = "python/lib/python3.12/lib-dynload/_fixture.so"
PYTHON_TEXTS = ("python/lib/python3.12/LICENSE.txt", "python/lib/python3.12/os.py",
                "python/lib/python3.12/json/__init__.py")
PYTHON_FILES = (PYTHON_PROGRAM, PYTHON_MODULE, *PYTHON_TEXTS)


def shipped_files():
    """Every file of the tools that an app carries, as far as they are built here."""
    return ([f"bin/{name}" for name in check.PROGRAMS]
            + [f"lib/{name}" for name in sorted(check.ALLOWED)]
            + [f"share/qemu/{name}" for name in check.FIRMWARE]
            + list(PYTHON_FILES))


def digest(content):
    return hashlib.sha256(content).hexdigest()


def python_pin():
    return next(c for c in fetch.load(SOURCES) if c["name"] == "python")


def listed_texts(components):
    """(entry, member of its source archive, the list's record of it) for every
    licence text that sources.json names."""
    return [(entry["name"], spec) for entry in fetch.entries(components)
            for source in entry["sources"] for spec in source.get("licence_files", [])]


def notices_table(components):
    """Notices that name every component as the check wants them."""
    rows = [f"| {e['name']} | {e['version']} | {e['licence']} | texts |"
            for e in fetch.entries(components)]
    return "\n".join(["# Notices", "", "| Component | Version | Licence | Notes |",
                      "|---|---|---|---|", *rows, ""])


# sources.json's components, and the libraries built into the Python binary.
COMPONENTS = ["e2fsprogs", "gettext", "glib", "ipxe-e1000", "ipxe-pcnet", "kvmvapic",
              "libslirp", "pcre2", "pixman", "python", "qemu", "seabios", "seavgabios"]
BUILT_INTO_PYTHON = ["bzip2", "expat", "libffi", "libuuid", "mpdecimal", "openssl",
                     "sqlite", "xz"]
# What each component's archive says about the files that are shipped.
VERSIONS_AND_LICENCES = {
    "qemu": ("11.1.3", "GPL-2.0-only"),
    "seabios": ("1.17.0", "LGPL-3.0-only AND BSD-3-Clause AND MIT"),
    "seavgabios": ("1.17.0", "LGPL-3.0-only"),
    "ipxe-e1000": ("snapshot in QEMU 11.1.3", "GPL-2.0-or-later"),
    "ipxe-pcnet": ("snapshot in QEMU 11.1.3", "GPL-2.0-only"),
    "kvmvapic": ("11.1.3", "GPL-2.0-or-later"),
    "e2fsprogs": ("1.47.4", "GPL-2.0-only AND GPL-2.0-or-later AND LGPL-2.0-only AND "
                            "LGPL-2.0-or-later AND BSD-3-Clause AND MIT AND Kazlib"),
    "glib": ("2.90.2", "LGPL-2.1-or-later"),
    "pcre2": ("10.49", "BSD-3-Clause WITH PCRE2-exception"),
    "gettext": ("1.0", "LGPL-2.1-or-later"),
    "pixman": ("0.46.4", "MIT"),
    "libslirp": ("4.9.7", "BSD-3-Clause AND MIT"),
    "python": ("3.12.16+20261124", "PSF-2.0"),
    "openssl": ("3.5.9", "Apache-2.0"),
    "sqlite": ("3.54.1", "blessing"),
    "libffi": ("3.8.1", "MIT"),
    "xz": ("5.8.4", "0BSD"),
    "bzip2": ("1.0.8", "bzip2-1.0.6"),
    "expat": ("2.11.0", "MIT"),
    "mpdecimal": ("4.0.0", "BSD-2-Clause"),
    "libuuid": ("1.0.3", "BSD-3-Clause"),
}
# Whose notices are collected from what the build compiled, and whose from source
# folders, because QEMU ships the firmware already built.
COMPILED = ("e2fsprogs", "gettext", "glib", "libslirp", "pcre2", "pixman", "qemu")
PREBUILT = ("ipxe-e1000", "ipxe-pcnet", "kvmvapic", "seabios", "seavgabios")
# Which component each firmware file belongs to.
FIRMWARE_OWNERS = {
    "bios-256k.bin": "seabios",
    "vgabios-stdvga.bin": "seavgabios",
    "kvmvapic.bin": "kvmvapic",
    "efi-e1000.rom": "ipxe-e1000",
    "efi-pcnet.rom": "ipxe-pcnet",
    "keymaps/en-us": "qemu",
}
# The sources of Python and of what is built into it, as downloaded and approved.
PYTHON_SOURCE_PINS = {
    "Python-3.12.16.tar.xz":
        "b5796915dc45ff745cfb4e990a7e7c93d6f546328a102ce31448d69ebc37575c",
    "openssl-3.5.9.tar.gz":
        "603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a",
    "sqlite-autoconf-3540100.tar.gz":
        "926ef8d3eab93fbf6e06011901273eec076b25594a4e1cdadd50c987f4f6d64e",
    "libffi-3.8.1.tar.gz":
        "81e879c094cc5ec3186c48510c6385ac6b3e866192e8bc71a35245703757ee40",
    "bzip2-1.0.8.tar.gz":
        "ab5a03176ee106d3f0fa90e381da478ddae405918153cca248e682cd0c4a2269",
    "expat-2.11.0.tar.xz":
        "61e7614b602201c28a189dafee78f5bceaee192bbde46a930752ff09cf5542fa",
    "libuuid-1.0.3.tar.gz":
        "46af3275291091009ad7f1b899de3d0cea0252737550e7919d17237997db5644",
    "mpdecimal-4.0.0.tar.gz":
        "942445c3245b22730fd41a67a7c5c231d11cb1b9936b9c0f76334fb7d0b4468c",
    "python-build-standalone-20261124.tar.gz":
        "681b8cbee298230348ff774c20dab36e6d849c8974be0bda5c3df8677bf52488",
    "xz-5.8.4.tar.gz":
        "0014c7886930454fe8bd4228665b51af55eeae560ea135c9c4cd33f55b2591d9",
}


def pinned_tree(files):
    """What sources.json says of a python folder that holds {file: content}. Written
    out here, so that the sum the scripts make is checked against it."""
    lines = b"".join(name.encode() + b"\0" + digest(files[name]).encode() + b"\n"
                     for name in sorted(files))
    return {"files": len(files), "sha256": digest(lines)}


def files_under(folder, start):
    """{path from `start`: content} for every file in a folder."""
    return {path.relative_to(start).as_posix(): path.read_bytes()
            for path in folder.rglob("*") if path.is_file()}


class PythonTreeTests(unittest.TestCase):
    """check.py compares a python folder with what sources.json pins, file for file,
    without needing the archive."""

    FILES = {"python/bin/python3": b"interpreter",
             "python/lib/os.py": b"# os\n",
             "python/lib/json/__init__.py": b""}

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos tree test ")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve() / "tools"
        for name, content in self.FILES.items():
            self.write(name, content)
        self.component = {"name": "python", "unpacked": pinned_tree(self.FILES)}

    def write(self, name, content=b"added"):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        return path

    def problems(self):
        return check.python_problems(self.root, self.component)

    def assert_one(self, *words):
        problems = self.problems()
        self.assertEqual(len(problems), 1, problems)
        for word in words:
            self.assertIn(word, problems[0])

    def test_the_pinned_files_are_fine_whatever_else_is_beside_them(self):
        self.write("bin/qemu-img")
        (self.root / "python" / "an empty folder" / "inner").mkdir(parents=True)
        self.assertEqual(self.problems(), [])

    def test_an_added_file_is_reported(self):
        for name in ("python/lib/site-packages/sitecustomize.py", "python/lib/.DS_Store",
                     "python/lib/stray.pyc", "python/lib/json/__pycache__/a.pyc",
                     "python/extra/deeper/file", "python/top"):
            with self.subTest(name=name):
                path = self.write(name)
                self.assert_one("not the pinned Python", "4 files", "pins 3")
                path.unlink()
        self.assertEqual(self.problems(), [])

    def test_a_missing_file_is_reported(self):
        for name, content in self.FILES.items():
            with self.subTest(name=name):
                (self.root / name).unlink()
                self.assert_one("not the pinned Python", "2 files")
                self.write(name, content)

    def test_a_changed_file_is_reported(self):
        for content in (b"# oS\n", b"# os\n ", b""):
            with self.subTest(content=content):
                self.write("python/lib/os.py", content)
                self.assert_one("not the pinned Python", "3 files")

    def test_a_renamed_or_exchanged_file_is_reported(self):
        library = self.root / "python" / "lib"
        (library / "os.py").rename(library / "so.py")
        self.assert_one("not the pinned Python")
        (library / "so.py").rename(library / "os.py")
        (library / "os.py").write_bytes(b"")
        (library / "json" / "__init__.py").write_bytes(b"# os\n")
        self.assert_one("not the pinned Python")

    def test_a_link_is_reported_even_to_the_very_same_content(self):
        outside = self.root.parent / "outside"
        outside.mkdir()
        path = self.root / "python" / "lib" / "os.py"
        path.rename(outside / "os.py")
        path.symlink_to(outside / "os.py")
        self.assert_one("python/lib/os.py: is a link")
        path.unlink()
        (outside / "os.py").rename(path)
        (self.root / "python" / "linked").symlink_to(outside)
        self.assert_one("python/linked: is a link")
        (self.root / "python" / "linked").unlink()
        (self.root / "python").rename(outside / "python")
        (self.root / "python").symlink_to(outside / "python")
        self.assert_one("python: is not a folder")

    def test_what_is_not_an_ordinary_file_is_reported(self):
        os.mkfifo(self.root / "python" / "lib" / "pipe")
        self.assert_one("python/lib/pipe: is not an ordinary file")

    @unittest.skipIf(os.getuid() == 0, "the administrator can read everything")
    def test_what_cannot_be_read_is_reported(self):
        for name in ("python/lib/json", "python/lib/os.py"):
            with self.subTest(name=name):
                path = self.root / name
                mode = path.stat().st_mode
                path.chmod(0)
                self.addCleanup(path.chmod, mode)
                self.assert_one(f"{name}: cannot be read")
                path.chmod(mode)

    def test_a_missing_python_folder_is_reported(self):
        shutil.rmtree(self.root / "python")
        self.assert_one("python: cannot be read")

    def test_without_a_pin_nothing_passes(self):
        del self.component["unpacked"]
        self.assert_one("sources.json does not pin")

    def test_sources_json_pins_the_python_folder(self):
        pin = python_pin()["unpacked"]
        self.assertEqual(sorted(pin), ["files", "sha256"])
        self.assertGreater(pin["files"], 100)
        self.assertRegex(pin["sha256"], r"^[0-9a-f]{64}$")

    def test_the_command_compares_python_with_its_pin(self):
        sources = self.root.parent / "sources.json"
        sources.write_text(json.dumps([{**python_pin(), "upstream_text": {},
                                        "unpacked": pinned_tree(self.FILES)}]))
        for added in (False, True):
            with self.subTest(added=added):
                if added:
                    self.write("python/lib/sitecustomize.py")
                output = io.StringIO()
                with mock.patch.object(fetch, "SOURCES", sources), \
                        contextlib.redirect_stdout(output):
                    check.main([str(self.root)])
                self.assertEqual("PROBLEM python: is not the pinned Python" in
                                 output.getvalue(), added, output.getvalue())


class Replies(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        status, headers, body = self.server.replies.get(self.path, (404, {}, b"not here"))
        self.send_response(status)
        for name, value in {"Content-Length": str(len(body)), **headers}.items():
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *arguments):
        pass


class SourceTests(unittest.TestCase):
    def test_every_component_is_pinned(self):
        for c in fetch.load(SOURCES):
            self.assertRegex(c["sha256"], r"^[0-9a-f]{64}$", c["name"])
            self.assertTrue(c["url"].startswith("https://"))
            self.assertTrue(c["licence"] and c["version"] and c["files"])

    def test_the_agreed_components_are_listed_once_each(self):
        components = fetch.load(SOURCES)
        self.assertEqual(sorted(c["name"] for c in components), COMPONENTS)
        self.assertEqual(sorted(e["name"] for e in fetch.entries(components)),
                         sorted(COMPONENTS + BUILT_INTO_PYTHON))

    def test_each_has_the_version_and_licence_its_archive_states(self):
        self.assertEqual({e["name"]: (e["version"], e["licence"])
                          for e in fetch.entries(fetch.load(SOURCES))},
                         VERSIONS_AND_LICENCES)

    def test_each_firmware_file_belongs_to_the_project_it_comes_from(self):
        components = fetch.load(SOURCES)
        for name, owner in FIRMWARE_OWNERS.items():
            entry = licences.listing_entry(f"share/qemu/{name}", components)
            self.assertEqual((entry["name"], entry["version"], entry["licence"]),
                             (owner, *VERSIONS_AND_LICENCES[owner]), name)
        self.assertEqual(sorted(FIRMWARE_OWNERS), sorted(check.FIRMWARE))

    def test_the_firmware_sources_are_the_ones_inside_the_qemu_archive(self):
        components = {e["name"]: e for e in fetch.entries(fetch.load(SOURCES))}
        qemu = [(s["url"], s["sha256"]) for s in components["qemu"]["sources"]]
        for name in ("seabios", "seavgabios", "ipxe-e1000", "ipxe-pcnet", "kvmvapic"):
            self.assertEqual([(s["url"], s["sha256"])
                              for s in components[name]["sources"]], qemu, name)

    def test_python_is_sourced_from_what_it_was_built_from(self):
        components = fetch.load(SOURCES)
        pins = {name: record["sha256"]
                for name, record in fetch.source_archives(components).items()}
        for name, sha256 in PYTHON_SOURCE_PINS.items():
            self.assertEqual(pins.get(name), sha256, name)
        # The prebuilt archive is what the build unpacks, not source.
        binary = fetch.file_name(python_pin()["url"])
        self.assertNotIn(binary, pins)
        self.assertIn(binary, [fetch.saved_name(r) for _, r in fetch.archives(components)])

    def test_every_entry_names_licence_texts_with_their_sums(self):
        components = fetch.load(SOURCES)
        named = {name for name, _ in listed_texts(components)}
        self.assertEqual(named, set(VERSIONS_AND_LICENCES))
        for name, spec in listed_texts(components):
            self.assertRegex(spec["sha256"], r"^[0-9a-f]{64}$", name)
            if "notices" in spec:
                continue
            parts = spec["member"].split("/")
            self.assertTrue(len(parts) > 1 and not {"", ".", ".."} & set(parts),
                            spec["member"])

    def test_what_is_compiled_and_the_firmware_have_collected_notices(self):
        collected = {}
        for name, spec in listed_texts(fetch.load(SOURCES)):
            if "notices" in spec:
                self.assertNotIn(name, collected)
                self.assertEqual(spec["notices"], "collected-notices.txt")
                collected[name] = spec
        self.assertEqual(sorted(collected), sorted(COMPILED + PREBUILT))
        for name in COMPILED:
            self.assertEqual(collected[name].get("build"), name)
        for name in PREBUILT:
            self.assertTrue(collected[name].get("folders"), name)
        for name, folder in (("seabios", "roms/seabios/src"),
                             ("seavgabios", "roms/seabios/vgasrc"),
                             ("seavgabios", "roms/seabios/src"),
                             ("ipxe-e1000", "roms/ipxe/src"),
                             ("ipxe-e1000", "roms/ipxe/src/drivers/net/intel.c"),
                             ("ipxe-pcnet", "roms/ipxe/src/drivers/net/pcnet32.c"),
                             ("kvmvapic", "pc-bios/optionrom/kvmvapic.S")):
            self.assertIn(folder, collected[name]["folders"], name)

    def test_the_firmware_licence_texts_are_the_ones_inside_the_qemu_archive(self):
        texts = {}
        for name, spec in listed_texts(fetch.load(SOURCES)):
            if "notices" in spec:
                continue
            texts.setdefault(name, set()).add(spec["member"].split("/", 1)[1])
        for name in ("seabios", "seavgabios"):
            self.assertLessEqual({"roms/seabios/COPYING", "roms/seabios/COPYING.LESSER"},
                                 texts[name])
        for name in ("ipxe-e1000", "ipxe-pcnet"):
            self.assertLessEqual({"roms/ipxe/COPYING", "roms/ipxe/COPYING.GPLv2",
                                  "roms/ipxe/COPYING.UBDL"}, texts[name])
        self.assertLessEqual({"pc-bios/optionrom/kvmvapic.S", "COPYING"},
                             texts["kvmvapic"])

    def test_two_pins_for_one_file_name_are_refused(self):
        entry = {"name": "x", "version": "1", "licence": "MIT", "files": ["bin/x"],
                 "url": "https://example.invalid/shared.tar", "sha256": "0" * 64}
        self.assert_not_loaded([entry, {**entry, "name": "y", "sha256": "1" * 64}],
                               "shared.tar")

    def test_a_built_in_library_without_its_source_is_refused(self):
        entry = {"name": "x", "version": "1", "licence": "MIT", "files": ["bin/x"],
                 "url": "https://example.invalid/x.tar", "sha256": "0" * 64,
                 "includes": [{"name": "inner", "version": "2", "licence": "MIT"}]}
        self.assert_not_loaded([entry], "inner.*url.*sha256")
        self.assert_not_loaded([{**entry, "includes": [], "source": [{}]}],
                               "x.*url.*sha256")

    def assert_not_loaded(self, components, message):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "sources.json"
            path.write_text(json.dumps(components))
            with self.assertRaisesRegex(ValueError, message):
                fetch.load(path)

    def test_every_shipped_file_belongs_to_exactly_one_component(self):
        components = fetch.load(SOURCES)
        for name in shipped_files():
            claimed = [c["name"] for c in components
                       if any(fnmatch.fnmatchcase(name, glob) for glob in c["files"])]
            self.assertEqual(len(claimed), 1, f"{name}: {claimed}")

    def test_only_libraries_that_the_programs_load_are_expected(self):
        self.assertEqual(sorted(check.ALLOWED),
                         ["libglib-2.0.0.dylib", "libintl.8.dylib", "libpcre2-8.0.dylib",
                          "libpixman-1.0.dylib", "libslirp.0.dylib"])
        # GLib builds these as well; none of the four programs loads them.
        globs = [glob for c in fetch.load(SOURCES) for glob in c["files"]]
        for name in ("gio", "gobject", "gmodule", "gthread"):
            library = f"lib/lib{name}-2.0.0.dylib"
            self.assertFalse(any(fnmatch.fnmatchcase(library, glob) for glob in globs),
                             library)

    def test_incomplete_entry_is_refused(self):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "sources.json"
            path.write_text(json.dumps([{"name": "x", "version": "1",
                                         "url": "https://example.invalid/x.tar"}]))
            with self.assertRaisesRegex(ValueError, "x.*sha256"):
                fetch.load(path)


class FetchTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos tools test ")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name)
        self.folder = self.temporary / "sources"
        self.folder.mkdir()
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Replies)
        self.server.replies = {}
        thread = threading.Thread(target=self.server.serve_forever, args=(0.01,),
                                  daemon=True)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def local_url(self, body, path="/payload.tar", status=200, headers=None):
        self.server.replies[path] = (status, headers or {}, body)
        return f"http://127.0.0.1:{self.server.server_port}{path}"

    def component(self, url, body=b"payload"):
        return {"name": "x", "version": "1", "url": url,
                "sha256": hashlib.sha256(body).hexdigest()}

    def test_wrong_download_is_refused_and_not_kept(self):
        bad = {"name": "x", "version": "1", "url": self.local_url(b"payload"), "sha256": "0" * 64}
        with self.assertRaises(fetch.Mismatch):
            fetch.fetch(bad, self.folder)
        self.assertEqual(list(self.folder.iterdir()), [])

    def test_matching_download_is_kept_under_its_own_file_name(self):
        url = self.local_url(b"payload", "/releases/tool-1%2B2.tar.gz")
        got = fetch.fetch(self.component(url), self.folder)
        self.assertEqual(got, self.folder / "tool-1+2.tar.gz")
        self.assertEqual(got.read_bytes(), b"payload")
        self.assertEqual(list(self.folder.iterdir()), [got])

    def test_missing_destination_folder_is_made(self):
        folder = self.temporary / "new" / "sources"
        got = fetch.fetch(self.component(self.local_url(b"payload")), folder)
        self.assertEqual(got.read_bytes(), b"payload")

    def test_a_file_already_there_that_is_the_pinned_one_is_kept_without_a_request(self):
        kept = self.folder / "payload.tar"
        kept.write_bytes(b"payload")
        before = kept.stat().st_mtime_ns
        # Nothing answers at this address: any request would fail.
        url = f"http://127.0.0.1:{self.server.server_port}/payload.tar"
        got = fetch.fetch(self.component(url), self.folder)
        self.assertEqual(got, kept)
        self.assertEqual((kept.read_bytes(), kept.stat().st_mtime_ns), (b"payload", before))
        self.assertEqual(list(self.folder.iterdir()), [kept])

    def test_a_file_there_that_is_not_the_pinned_one_is_fetched_again(self):
        old = self.folder / "payload.tar"
        old.write_bytes(b"payloaX")  # the right size, the wrong content
        got = fetch.fetch(self.component(self.local_url(b"payload")), self.folder)
        self.assertEqual(got.read_bytes(), b"payload")
        old.write_bytes(b"short")
        fetch.fetch(self.component(self.local_url(b"payload")), self.folder)
        self.assertEqual(old.read_bytes(), b"payload")

    def test_a_folder_or_link_of_that_name_is_not_taken_for_the_file(self):
        (self.temporary / "elsewhere").write_bytes(b"payload")
        (self.folder / "payload.tar").symlink_to(self.temporary / "elsewhere")
        got = fetch.fetch(self.component(self.local_url(b"payload")), self.folder)
        self.assertFalse(got.is_symlink())
        self.assertEqual(got.read_bytes(), b"payload")

    def test_a_wrong_download_does_not_replace_a_file_already_there(self):
        kept = self.folder / "payload.tar"
        kept.write_bytes(b"earlier")
        with self.assertRaises(fetch.Mismatch):
            fetch.fetch(self.component(self.local_url(b"changed")), self.folder)
        self.assertEqual(kept.read_bytes(), b"earlier")
        self.assertEqual(list(self.folder.iterdir()), [kept])

    def test_cut_off_download_is_refused_and_not_kept(self):
        url = self.local_url(b"pay", headers={"Content-Length": "7"})
        with self.assertRaises(fetch.Mismatch):
            fetch.fetch(self.component(url), self.folder)
        self.assertEqual(list(self.folder.iterdir()), [])

    def test_failed_request_leaves_nothing(self):
        url = self.local_url(b"gone", status=404)
        with self.assertRaises(OSError):
            fetch.fetch(self.component(url), self.folder)
        self.assertEqual(list(self.folder.iterdir()), [])

    def test_only_https_and_this_computer_are_accepted(self):
        # .invalid never resolves, so a missing check cannot reach a real server.
        for url in ("http://example.invalid/x.tar", "ftp://example.invalid/x.tar",
                    "file:///etc/hosts", "http://127.0.0.1.example.invalid/x.tar",
                    "http://127.0.0.1@example.invalid/x.tar"):
            with self.subTest(url=url), self.assertRaisesRegex(ValueError, "https"):
                fetch.fetch(self.component(url), self.folder)
        self.assertEqual(list(self.folder.iterdir()), [])

    def test_redirect_to_an_accepted_address_is_followed(self):
        mirror = self.local_url(b"payload", "/mirror/payload.tar")
        url = self.local_url(b"", status=302, headers={"Location": mirror})
        got = fetch.fetch(self.component(url), self.folder)
        self.assertEqual(got.read_bytes(), b"payload")

    def test_redirect_away_from_https_is_refused(self):
        url = self.local_url(b"", status=302,
                             headers={"Location": "http://example.invalid/x.tar"})
        with self.assertRaisesRegex(ValueError, "https"):
            fetch.fetch(self.component(url), self.folder)
        self.assertEqual(list(self.folder.iterdir()), [])

    def test_address_cannot_name_a_file_outside_the_folder(self):
        for path in ("/", "/a/..", "/..%2Fescape", "/%2E%2E"):
            url = self.local_url(b"payload", path)
            with self.subTest(path=path), self.assertRaisesRegex(ValueError, "file name"):
                fetch.fetch(self.component(url), self.folder)
        self.assertEqual(list(self.temporary.iterdir()), [self.folder])
        self.assertEqual(list(self.folder.iterdir()), [])

    def run_main(self, components):
        sources = self.temporary / "sources.json"
        sources.write_text(json.dumps(components))
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            status = fetch.main([str(self.folder)], sources=sources)
        return status, output.getvalue()

    def test_a_source_may_say_what_it_is_saved_as(self):
        url = self.local_url(b"payload", "/archive/refs/tags/20261124.tar.gz")
        got = fetch.fetch({**self.component(url), "file": "scripts-20261124.tar.gz"},
                          self.folder)
        self.assertEqual(got, self.folder / "scripts-20261124.tar.gz")
        self.assertEqual(list(self.folder.iterdir()), [got])

    def test_a_saved_name_cannot_leave_the_folder(self):
        for name in ("../escape", "a/b", "..", ".", ""):
            component = {**self.component(self.local_url(b"payload")), "file": name}
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, "file name"):
                fetch.fetch(component, self.folder)
        self.assertEqual(list(self.temporary.iterdir()), [self.folder])
        self.assertEqual(list(self.folder.iterdir()), [])

    def pin(self, name):
        body = name.encode()
        return {"url": self.local_url(body, f"/{name}.tar"), "sha256": digest(body)}

    def test_command_fetches_everything_listed(self):
        # A component, the sources of one that is not built from source, what is
        # built into it, and a second component from the first one's archive.
        one = {"name": "one", "version": "1", "licence": "MIT", "files": ["bin/one"],
               **self.pin("one")}
        again = {**one, "name": "again", "files": ["bin/again"]}
        whole = {"name": "whole", "version": "1", "licence": "MIT",
                 "files": ["bin/whole"], **self.pin("binary"),
                 "source": [self.pin("its-source"),
                            {**self.pin("its-scripts"), "file": "scripts.tar"}],
                 "includes": [{"name": "inner", "version": "1", "licence": "MIT",
                               **self.pin("inner")}]}
        status, output = self.run_main([one, again, whole])
        self.assertEqual(status, 0, output)
        self.assertEqual(sorted(p.name for p in self.folder.iterdir()),
                         ["binary.tar", "inner.tar", "its-source.tar", "one.tar",
                          "scripts.tar"])
        self.assertEqual((self.folder / "scripts.tar").read_bytes(), b"its-scripts")
        self.assertEqual(output.count("one.tar"), 1, output)
        self.assertRegex(output, r"OK\s+inner 1: inner.tar")

    def test_command_says_what_it_kept_and_fetches_only_the_rest(self):
        (self.folder / "kept.tar").write_bytes(b"kept")
        kept = {"name": "kept", "version": "1", "licence": "MIT", "files": ["bin/kept"],
                "url": f"http://127.0.0.1:{self.server.server_port}/kept.tar",
                "sha256": digest(b"kept")}
        fresh = {"name": "fresh", "version": "1", "licence": "MIT", "files": ["bin/fresh"],
                 **self.pin("fresh")}
        status, output = self.run_main([kept, fresh])
        self.assertEqual(status, 0, output)
        self.assertRegex(output, r"OK\s+kept 1: kept.tar \(already here\)")
        self.assertNotRegex(output, r"fresh.tar \(already here\)")

    def test_command_reports_every_bad_download_and_fails(self):
        components = [
            {**self.component(self.local_url(body, f"/{name}.tar"), expected),
             "name": name, "licence": "MIT", "files": [f"bin/{name}"]}
            for name, body, expected in [("first", b"changed", b"first"),
                                         ("second", b"second", b"second")]]
        status, output = self.run_main(components)
        self.assertEqual(status, 1, output)
        self.assertRegex(output, r"FAILED\s+first")
        self.assertEqual([p.name for p in self.folder.iterdir()], ["second.tar"])


class LiveRunnerGuardTests(unittest.TestCase):
    """What tests/live/run.sh turns down before it makes anything. A copy of the
    script in a made-up repository runs with a made-up home folder, and its
    archive folder is empty, so even a broken check has nothing to work with."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos live test ")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name).resolve()
        self.repository = self.temporary / "repository"
        self.script = self.repository / "tests" / "live" / "run.sh"
        self.script.parent.mkdir(parents=True)
        shutil.copy2(LIVE_RUNNER, self.script)
        self.archives = self.temporary / "archives"
        self.archives.mkdir()
        self.home = self.temporary / "home"
        self.support = self.home / "Library" / "Application Support"
        self.support.mkdir(parents=True)
        self.data = self.support / "Classic webOS"

    def everything(self):
        return sorted(str(path) for path in self.temporary.rglob("*"))

    def run_script(self, work, *options, cwd=None):
        return subprocess.run(
            [str(self.script), str(self.archives), str(work), *map(str, options)],
            capture_output=True, text=True, timeout=60, cwd=cwd or self.temporary,
            env={**os.environ, "HOME": str(self.home)})

    def assert_refused(self, work, cwd=None):
        before = self.everything()
        result = self.run_script(work, cwd=cwd)
        self.assertNotEqual(result.returncode, 0, work)
        self.assertIn("refusing", result.stderr, work)
        self.assertEqual(self.everything(), before, work)

    def test_work_folder_in_the_repository_is_refused(self):
        link = self.temporary / "link to repository"
        link.symlink_to(self.repository)
        inner = self.temporary / "link into repository"
        inner.symlink_to(self.repository / "tests")
        for work in (self.repository, self.repository / "work" / "live",
                     link, link / "new" / "live", inner / "live", inner / ".." / "live",
                     self.temporary / "REPOSITORY" / "live"):
            with self.subTest(work=work):
                self.assert_refused(work)
        with self.subTest("relative"):
            self.assert_refused("live", cwd=self.repository / "tests")

    def test_owner_data_folder_is_refused(self):
        with self.subTest("not made yet"):
            self.assert_refused(self.data)
            self.assert_refused(self.data / "live")
            self.assert_refused(self.support / "classic webos" / "live")
        self.data.mkdir()
        link = self.temporary / "link to data"
        link.symlink_to(self.data)
        for work in (self.data, self.data / "Devices", link, link / "live"):
            with self.subTest(work=work):
                self.assert_refused(work)

    def test_the_account_data_folder_is_refused_whatever_home_says(self):
        account = Path(pwd.getpwuid(os.getuid()).pw_dir)
        self.assert_refused(account / "Library" / "Application Support" / "Classic webOS")

    def test_work_folder_from_an_earlier_run_is_refused(self):
        work = self.temporary / "work"
        (work / "data").mkdir(parents=True)
        self.assert_refused(work)
        (work / "data").rmdir()
        (work / "data").symlink_to(self.temporary / "nowhere")
        self.assert_refused(work)

    def test_nothing_the_script_makes_may_be_there_already(self):
        for name in ("source", "archives", "device-app", "harness", "evidence"):
            work = self.temporary / f"work with {name}"
            work.mkdir()
            (work / name).symlink_to(self.repository)
            with self.subTest(name=name):
                self.assert_refused(work)

    def test_an_ordinary_work_folder_gets_as_far_as_the_archives(self):
        before = self.everything()
        result = self.run_script(self.temporary / "work")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("refusing", result.stderr)
        self.assertIn("archive", result.stderr)
        self.assertEqual(self.everything(), before)

    def prefix(self, *without):
        for name in ARCHIVES:
            (self.archives / name).write_bytes(b"")
        tools = self.temporary / "tools"
        for name in CARRIED_TOOLS:
            if name not in without:
                path = tools / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("#!/bin/sh\n")
                path.chmod(0o755)
        return tools

    def test_tools_to_carry_must_all_be_there(self):
        for missing in CARRIED_TOOLS:
            with self.subTest(missing=missing):
                shutil.rmtree(self.temporary / "tools", ignore_errors=True)
                tools = self.prefix(missing)
                before = self.everything()
                result = self.run_script(self.temporary / "work", "--bundled", tools)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"no program {missing}", result.stderr)
                self.assertEqual(self.everything(), before)

    def test_tools_are_either_chosen_or_carried(self):
        tools = self.prefix()
        before = self.everything()
        for options in (("--tools", tools, "--bundled", tools), ("--bundled",),
                        ("--bundled", ""), ("--carried", tools)):
            with self.subTest(options=options):
                result = self.run_script(self.temporary / "work", *options)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("usage:", result.stderr)
                self.assertEqual(self.everything(), before)

    def test_a_tools_folder_without_the_tools_stops_the_run(self):
        # Otherwise the app would quietly use whatever else is installed.
        for name in ARCHIVES:
            (self.archives / name).write_bytes(b"")
        tools = self.temporary / "tools"
        (tools / "bin").mkdir(parents=True)
        before = self.everything()
        result = self.run_script(self.temporary / "work", "--tools", tools)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("qemu-system-i386", result.stderr)
        self.assertEqual(self.everything(), before)


class LiveRunnerResultTests(unittest.TestCase):
    """What tests/live/run.sh reports. A copy of the script runs in a made-up
    repository; the compiler, the signer, the preferences tool and the process
    list are stand-ins, so nothing is built and no guest is booted."""

    VERSIONS = ("1.4.5", "2.2.4", "3.0.5")

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos result test ")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name).resolve()
        self.repository = self.temporary / "repository"
        self.script = self.repository / "tests" / "live" / "run.sh"
        self.script.parent.mkdir(parents=True)
        shutil.copy2(LIVE_RUNNER, self.script)
        (self.script.parent / "live.swift").write_text("")
        self.program(self.repository / "scripts" / "build-app.sh", """
            app="$(dirname "$0")/../app/build/WebOS Emulator.app/Contents"
            mkdir -p "$app/MacOS" "$app/Resources/Runtime"
            printf '%s' "${WEBOS_TOOLS:-}" > "$FAKE/build.tools"
            if [ -n "${WEBOS_TOOLS:-}" ] && [ ! -e "$FAKE/build.without-tools" ]; then
              cp -R "$WEBOS_TOOLS" "$app/Resources/Tools"
            fi
            printf '#!/bin/sh\\nprintf "%%s\\\\n" "$PATH" "$*" > "$FAKE/prepare.ran"\\n' \\
              > "$app/MacOS/WebOSEmulator"
            chmod +x "$app/MacOS/WebOSEmulator"
            printf '%s' '<plist version="1.0"><dict><key>CFBundleIdentifier</key>' \\
              '<string>x</string></dict></plist>' > "$app/Info.plist"
            """)
        (self.repository / "scripts" / "build-ipk.py").write_text("")
        subprocess.run(["git", "init", "--quiet", str(self.repository)], check=True)
        subprocess.run(["git", "-C", str(self.repository), "add", "--all"], check=True)

        stand_ins = self.temporary / "stand-ins"
        # A machine is running once a test, or a stand-in harness, says so.
        self.program(stand_ins / "pgrep", '[ -e "$FAKE/machine" ]')
        self.program(stand_ins / "defaults", '[ -e "$FAKE/preference.$2.${3:-}" ]')
        self.program(stand_ins / "codesign", "exit 0")
        # "Compiles" a harness that prints what the test prepared for a version.
        self.program(stand_ins / "swiftc", """
            while [ $# -gt 1 ] && [ "$1" != -o ]; do shift; done
            cp "$FAKE/harness" "$2"
            chmod +x "$2"
            """)
        self.archives = self.temporary / "archives"
        self.archives.mkdir()
        for name in ARCHIVES:
            (self.archives / name).write_bytes(b"")
        self.fake = self.temporary / "fake"
        self.fake.mkdir()
        for version in self.VERSIONS:
            self.harness(version)
        self.program(self.fake / "harness", """
            printf '%s\\n' "$PATH" "$*" "${WEBOS_LIVE_BUNDLED:-}" > "$FAKE/$1.ran"
            tools="$(dirname "$0")/Tools"
            if [ -e "$tools" ]; then (cd -P "$tools" && pwd) > "$FAKE/$1.tools"; fi
            if [ -e "$FAKE/$1.during" ]; then . "$FAKE/$1.during"; fi
            cat "$FAKE/$1.out"
            exit "$(cat "$FAKE/$1.status")"
            """)
        self.environment = {
            **os.environ, "HOME": str(self.temporary / "home"), "FAKE": str(self.fake),
            "PATH": f"{stand_ins}:/usr/bin:/bin:/usr/sbin:/sbin"}

    def program(self, path, body):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("#!/bin/sh\nset -e\n" + textwrap.dedent(body).strip() + "\n")
        path.chmod(0o755)

    def harness(self, version, status=0, result="PASS"):
        lines = [f"    1.0 {version} PASS a check"]
        if result:
            lines.append(f"    2.0 {version} RESULT {result}")
        (self.fake / f"{version}.out").write_text("\n".join(lines) + "\n")
        (self.fake / f"{version}.status").write_text(str(status))

    def run_script(self, *options, **environment):
        return subprocess.run(
            ["/bin/bash", str(self.script), str(self.archives), str(self.temporary / "work"),
             *map(str, options)],
            capture_output=True, text=True, timeout=120,
            env={**self.environment, **environment})

    def carried(self):
        """A stand-in prefix of tools for the app to carry."""
        prefix = self.temporary / "prefix"
        for name in CARRIED_TOOLS:
            self.program(prefix / name, "exit 0")
        return prefix

    def ran(self, name):
        return (self.fake / name).read_text().split("\n")

    def assert_failed(self, result, version):
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertRegex(result.stdout, rf"(?m)^FAIL: {version};")
        self.assertNotIn("PASS: every version", result.stdout)

    def test_every_version_reporting_a_pass_succeeds(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS: every version", result.stdout)

    def test_a_version_without_its_result_line_fails(self):
        self.harness("2.2.4", status=0, result=None)
        self.assert_failed(self.run_script(), "2.2.4")

    def test_a_version_whose_result_is_a_failure_fails(self):
        self.harness("3.0.5", status=0, result="FAIL (1)")
        self.assert_failed(self.run_script(), "3.0.5")

    def test_a_pass_line_does_not_excuse_a_failing_harness(self):
        self.harness("1.4.5", status=1)
        self.assert_failed(self.run_script(), "1.4.5")

    def test_another_version_s_result_line_does_not_count(self):
        (self.fake / "2.2.4.out").write_text("    2.0 1.4.5 RESULT PASS\n")
        self.assert_failed(self.run_script(), "2.2.4")

    def test_stopping_before_a_result_is_not_success(self):
        # The bash that macOS has leaves with status 0 when "set -u" stops a
        # script that has an exit trap.
        marker = 'echo "copying tracked source'
        text = self.script.read_text()
        self.assertEqual(text.count(marker), 1)
        self.script.write_text(text.replace(marker, f': "$never_set"\n{marker}'))
        result = self.run_script()
        self.assertIn("never_set", result.stderr)
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_carried_tools_are_the_only_ones_the_app_and_harness_can_use(self):
        prefix = self.carried()
        result = self.run_script("--bundled", prefix)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.fake / "build.tools").read_text(), str(prefix))
        system = "/usr/bin:/bin:/usr/sbin:/sbin"
        path, arguments = self.ran("prepare.ran")[:2]
        self.assertEqual(path, system)
        self.assertNotIn("DependencyDirectory", arguments)
        app = self.temporary / "work" / "device-app" / "WebOS Emulator.app"
        for version in self.VERSIONS:
            path, arguments, marker = self.ran(f"{version}.ran")[:3]
            self.assertEqual((path, marker), (system, "1"))
            self.assertNotIn("DependencyDirectory", arguments)
            # The harness's own folder leads to the very tools inside the app.
            self.assertEqual((self.fake / f"{version}.tools").read_text().strip(),
                             str(app / "Contents" / "Resources" / "Tools"))
        self.assertIn("the app is unchanged and its signature verifies", result.stdout)

    def test_a_build_without_carried_tools_never_takes_inherited_ones(self):
        result = self.run_script(WEBOS_TOOLS=str(self.carried()), WEBOS_LIVE_BUNDLED="1")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.fake / "build.tools").read_text(), "")
        self.assertEqual(self.ran("2.2.4.ran")[2], "")
        self.assertFalse((self.fake / "2.2.4.tools").exists())

    def test_an_app_built_without_the_tools_stops_the_run(self):
        (self.fake / "build.without-tools").write_text("")
        result = self.run_script("--bundled", self.carried())
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("without the tools", result.stderr)
        self.assertFalse((self.fake / "prepare.ran").exists())

    def test_a_tool_preference_stops_a_run_with_carried_tools(self):
        prefix = self.carried()
        for domain in ("localhost.validation.webos-diagnostic", "webos-live"):
            for key in ("DependencyDirectory", "FirmwareDirectory"):
                with self.subTest(domain=domain, key=key):
                    preference = self.fake / f"preference.{domain}.{key}"
                    preference.write_text("")
                    result = self.run_script("--bundled", prefix)
                    preference.unlink()
                    self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                    self.assertIn(f"{domain} {key}", result.stderr)
                    self.assertFalse((self.temporary / "work").exists())

    def assert_app_changed(self, during):
        (self.fake / "2.2.4.during").write_text(during + "\n")
        result = self.run_script("--bundled", self.carried())
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("FAIL: the app changed", result.stdout)
        self.assertNotIn("PASS: every version", result.stdout)

    def test_a_file_added_to_the_app_during_a_run_fails_it(self):
        self.assert_app_changed(': > "$tools/bin/added"')

    def test_a_file_made_and_removed_again_in_the_app_fails_the_run(self):
        self.assert_app_changed('sleep 1; : > "$tools/bin/added"; rm "$tools/bin/added"')

    def test_a_file_changed_in_the_app_during_a_run_fails_it(self):
        self.assert_app_changed('echo changed >> "$tools/bin/qemu-img"')

    def test_an_app_whose_signature_no_longer_verifies_fails_the_run(self):
        self.program(self.temporary / "stand-ins" / "codesign",
                     'case "$1" in --verify) [ ! -e "$FAKE/broken" ] ;; esac')
        (self.fake / "2.2.4.during").write_text(': > "$FAKE/broken"\n')
        result = self.run_script("--bundled", self.carried())
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("FAIL: the app's signature does not verify", result.stdout)

    def test_a_running_machine_stops_the_run_before_anything_is_made(self):
        (self.fake / "machine").write_text("")
        result = self.run_script()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("a machine is already running", result.stderr)
        self.assertFalse((self.temporary / "work").exists())

    def test_a_machine_that_appears_during_a_run_stops_it_before_the_next_boot(self):
        (self.fake / "1.4.5.during").write_text(': > "$FAKE/machine"\n')
        result = self.run_script()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("a machine is already running", result.stderr)
        self.assertFalse((self.fake / "2.2.4.ran").exists())

    def test_every_kind_of_machine_counts_as_running(self):
        calls = self.temporary / "pgrep calls"
        self.program(self.temporary / "stand-ins" / "pgrep",
                     f"printf '%s\\n' \"$*\" >> '{calls}'\nexit 1")
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        # Once at the start and once before each version.
        self.assertEqual(calls.read_text().splitlines(), ["-f qemu-system"] * 4)

    def test_the_status_of_an_earlier_failure_is_kept(self):
        self.program(self.temporary / "stand-ins" / "swiftc", "exit 1")
        result = self.run_script()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("harness did not build", result.stderr)


FEATURES = (
    "netdev user", "audiodev coreaudio", "audiodev wav", "audiodev none",
    "device usb-tablet", "device e1000", "device pcnet", "device AC97", "device VGA",
    "display cocoa", "display none")


class FeatureTests(unittest.TestCase):
    """check.py asks a QEMU what it can do. Small scripts stand in for QEMU."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos check test ")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name)
        self.calls = self.temporary / "calls"

    def stub(self, netdev, audiodev, device, display, start):
        """A program answering the four help requests; `start` runs otherwise."""
        def listing(lines):
            return "cat <<'END'\n" + "\n".join(lines) + "\nEND\nexit 0"
        path = self.temporary / "qemu-system-i386"
        path.write_text("\n".join([
            "#!/bin/sh",
            f"printf '%s\\n' \"$*\" >> '{self.calls}'",
            'case "$2 $3" in',
            '"-netdev help")', listing(netdev), ";;",
            '"-audiodev help")', listing(audiodev), ";;",
            '"-device help")', listing(device), ";;",
            '"-display help")', listing(display), ";;",
            "esac", start]) + "\n")
        path.chmod(0o755)
        return path

    def complete(self, start="""cat >/dev/null; echo '{"return": {}}'"""):
        return self.stub(
            ["Available netdev backend types:", "socket", "user"],
            ["Available audio drivers:", "none", "coreaudio", "wav"],
            [f'name "{name}", bus PCI' for name in ("e1000", "pcnet", "VGA")]
            + ['name "usb-tablet", bus usb-bus', 'name "AC97", bus PCI, alias "ac97"'],
            ["Available display backend types:", "none", "cocoa"], start)

    def test_a_complete_program_has_no_problems(self):
        self.assertEqual(check.feature_problems(self.complete()), [])

    def test_every_missing_feature_is_named(self):
        # Names that only resemble the wanted ones must not count.
        qemu = self.stub(
            ["Available netdev backend types:", "vhost-user"],
            ["Available audio drivers:", "dbus", "nonesuch", "wave"],
            ['name "e1000e", bus PCI', 'name "isa-vga", bus ISA', 'name "AC97x", bus PCI',
             'name "pcnet-old", bus PCI', 'name "tablet", bus usb-bus, alias "usb-tablet2"'],
            ["Available display backend types:", "cocoa-gl", "dbus"],
            "echo 'qemu: unknown option' >&2; exit 1")
        problems = check.feature_problems(qemu)
        for feature in FEATURES:
            self.assertIn(f"{feature} is missing", problems)
        refused = [p for p in problems if "not accepted" in p]
        self.assertEqual(len(refused), 2, problems)
        self.assertTrue(refused[0].startswith("-netdev user"), refused)
        self.assertTrue(refused[1].startswith("-vnc unix:"), refused)
        self.assertTrue(all("unknown option" in p for p in refused), refused)
        self.assertEqual(len(problems), len(FEATURES) + 2, problems)

    def test_the_options_the_app_needs_are_tried_on_a_paused_machine(self):
        check.feature_problems(self.complete())
        calls = self.calls.read_text()
        self.assertRegex(calls, r"(?m)^.*-S .*-netdev user,id=n,hostfwd=unix:/\S+/a-:1,"
                                r"guestfwd=tcp:10\.0\.2\.100:80-cmd:/usr/bin/true( |$)")
        self.assertRegex(calls, r"(?m)^.*-S .*-vnc unix:/\S+/v( |$)")

    def test_no_configuration_file_is_read_when_qemu_is_asked(self):
        # etc/qemu/qemu.conf beside QEMU could add features the app, which starts
        # it without that file, would not have.
        check.feature_problems(self.complete())
        calls = self.calls.read_text().splitlines()
        self.assertEqual(len(calls), 6, calls)
        for call in calls:
            self.assertTrue(call.startswith("-no-user-config "), call)

    def test_leaving_without_an_answer_is_not_acceptance(self):
        problems = check.feature_problems(self.complete("exit 0"))
        self.assertEqual(len(problems), 2, problems)
        self.assertTrue(all("not accepted" in p for p in problems), problems)

    def test_a_program_that_cannot_run_is_a_problem(self):
        problems = check.feature_problems(self.temporary / "absent")
        self.assertTrue(problems)
        self.assertIn("cannot be run", problems[0])


class ImageFormatTests(unittest.TestCase):
    """check.py asks qemu-img which disk formats it knows. Without VMDK support
    it takes the SDK's disk for a raw one and converts it without a complaint."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos format test ")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name)

    def stub(self, *formats):
        path = self.temporary / "qemu-img"
        path.write_text("\n".join([
            "#!/bin/sh", '[ "$*" = --help ] || exit 1', "cat <<'END'",
            "usage: qemu-img [OPTION]... COMMAND", "", "Supported image formats:", "",
            *(f"  {line}" for line in formats), "",
            "See the project's pages about vmdk, qcow2 and raw.", "END"]) + "\n")
        path.chmod(0o755)
        return path

    def test_the_formats_the_app_uses_are_enough(self):
        qemu_img = self.stub("blkdebug file qcow2", "raw throttle vmdk")
        self.assertEqual(check.image_problems(qemu_img), [])

    def test_every_missing_format_is_named(self):
        # Neither a name that resembles one nor the text after the list counts.
        qemu_img = self.stub("file qcow vmdk2 host_raw")
        self.assertEqual(check.image_problems(qemu_img),
                         [f"image format {name} is missing" for name in
                          ("qcow2", "raw", "vmdk")])

    def test_a_program_that_cannot_run_is_a_problem(self):
        problems = check.image_problems(self.temporary / "absent")
        self.assertIn("cannot be run", problems[0])


# Ways of letting a folder be listed but nothing in it be asked about.
LISTABLE_BUT_CLOSED = (0o444, 0o666)


@unittest.skipUnless(shutil.which("clang"), "needs clang")
class LinkTests(unittest.TestCase):
    """check.py reads what compiled files load. The fixtures are tiny libraries."""

    ALLOWED = {"libfake.dylib"}

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos link test ")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name).resolve()
        self.root = self.temporary / "tools"
        (self.root / "lib").mkdir(parents=True)
        (self.root / "bin").mkdir()
        self.source = self.temporary / "empty.c"
        self.source.write_text("int answer(void) { return 42; }\n")
        self.main = self.temporary / "main.c"
        self.main.write_text("int main(void) { return 0; }\n")

    def compile(self, output, *options, minimum="13.0", program=False, archs=("arm64",),
                module=False):
        output.parent.mkdir(parents=True, exist_ok=True)
        kind = ([str(self.main)] if program else
                ["-bundle" if module else "-dynamiclib", str(self.source)])
        processors = [word for arch in archs for word in ("-arch", arch)]
        subprocess.run(
            ["clang", *processors, f"-mmacosx-version-min={minimum}", *kind,
             "-Wl,-headerpad_max_install_names", *map(str, options), "-o", str(output)],
            check=True, capture_output=True)
        return output

    def library(self, path, name=None, *options, **settings):
        """A library at `path` that others will record as loading `name`; unless
        told otherwise, from the lib folder beside the loading file's folder."""
        return self.compile(path, "-install_name",
                            name or f"@loader_path/../lib/{path.name}", *options, **settings)

    def tool(self, *libraries, options=()):
        loads = [f"-Wl,-needed_library,{library}" for library in libraries]
        return self.compile(self.root / "bin" / "tool", *loads, *options, program=True)

    def vtool(self, source, *options):
        changed = source.with_name("changed")
        subprocess.run(["vtool", *options, "-output", str(changed), str(source)],
                       check=True, capture_output=True)
        changed.replace(source)

    def problems(self, allowed=None, root=None):
        return check.link_problems(root or self.root,
                                   self.ALLOWED if allowed is None else allowed)

    def assert_one(self, *words, problems=None):
        problems = self.problems() if problems is None else problems
        self.assertEqual(len(problems), 1, problems)
        for word in words:
            self.assertIn(word, problems[0])

    def test_system_libraries_and_a_listed_library_inside_are_fine(self):
        fake = self.library(self.root / "lib" / "libfake.dylib")
        self.tool(fake, options=("-framework", "CoreFoundation"))
        self.assertEqual(self.problems(), [])

    def test_a_folder_that_passes_still_passes_after_it_is_moved(self):
        self.tool(self.library(self.root / "lib" / "libfake.dylib"))
        (self.root / "lib" / "libfake-link.dylib").symlink_to("libfake.dylib")
        self.assertEqual(self.problems(), [])
        moved = self.temporary / "somewhere else"
        self.root.rename(moved)
        self.assertEqual(self.problems(root=moved), [])
        subprocess.run([str(moved / "bin" / "tool")], check=True)

    def test_an_absolute_load_into_the_folder_itself_is_reported(self):
        fake = self.root / "lib" / "libfake.dylib"
        self.library(fake, fake)
        self.tool(fake)
        problems = self.problems()
        self.assertEqual(len(problems), 2, problems)
        self.assertRegex(problems[0], rf"^bin/tool: loads {fake} by an absolute path")
        self.assertRegex(problems[1], rf"^lib/libfake.dylib: has the install name {fake}")

    def test_an_install_name_that_is_a_bare_file_name_is_reported(self):
        self.library(self.root / "lib" / "libfake.dylib", "libfake.dylib")
        self.assert_one("has the install name libfake.dylib")

    def test_a_homebrew_library_is_reported(self):
        outside = self.library(self.temporary / "libbrew.dylib",
                               "/opt/homebrew/opt/fake/lib/libbrew.dylib")
        self.library(self.root / "lib" / "libfake.dylib", None,
                     "-Wl,-needed_library," + str(outside))
        for allowed in (set(), {"libbrew.dylib", "libfake.dylib"}):
            self.assert_one("lib/libfake.dylib", "/opt/homebrew/opt/fake/lib/libbrew.dylib",
                            problems=self.problems(allowed))

    def test_a_system_looking_path_that_leaves_the_system_is_reported(self):
        outside = self.library(self.temporary / "libbrew.dylib",
                               "/usr/lib/../local/lib/libbrew.dylib")
        self.tool(outside)
        self.assert_one("/usr/lib/../local/lib/libbrew.dylib")

    def test_a_weakly_loaded_library_counts(self):
        outside = self.library(self.temporary / "libbrew.dylib",
                               "/usr/local/lib/libbrew.dylib")
        self.compile(self.root / "bin" / "tool", "-Wl,-weak_library," + str(outside),
                     program=True)
        self.assert_one("/usr/local/lib/libbrew.dylib")

    def test_a_library_inside_that_is_not_listed_is_reported(self):
        self.tool(self.library(self.root / "lib" / "libother.dylib"))
        self.assert_one("libother.dylib", "not on the list")

    def test_a_newer_minimum_macos_is_reported(self):
        for name, minimum in (("liba.dylib", "12.0"), ("libb.dylib", "13.0"),
                              ("libc14.dylib", "14.0"), ("libd131.dylib", "13.1")):
            self.library(self.root / "lib" / name, minimum=minimum)
        problems = self.problems()
        self.assertEqual(len(problems), 2, problems)
        self.assertRegex(problems[0], r"libc14\.dylib: needs macOS 14\.0")
        self.assertRegex(problems[1], r"libd131\.dylib: needs macOS 13\.1")

    def test_a_file_for_another_processor_is_reported(self):
        self.library(self.root / "lib" / "libfake.dylib", archs=("x86_64",))
        problems = self.problems()
        self.assertIn("lib/libfake.dylib: is not built for arm64", problems)
        self.assertIn("lib/libfake.dylib: holds code for x86_64; only arm64 is wanted",
                      problems)
        self.assertEqual(len(problems), 2, problems)

    def test_a_universal_file_is_reported(self):
        self.library(self.root / "lib" / "libfake.dylib", archs=("arm64", "x86_64"))
        self.assert_one("holds code for x86_64")

    def test_a_file_for_another_system_is_reported(self):
        fake = self.library(self.root / "lib" / "libfake.dylib")
        self.vtool(fake, "-set-build-version", "ios", "13.0", "13.0", "-replace")
        problems = self.problems()
        self.assertTrue(any("not for macOS" in p for p in problems), problems)

    def test_a_file_without_a_minimum_macos_is_reported(self):
        fake = self.library(self.root / "lib" / "libfake.dylib")
        self.vtool(fake, "-remove-build-version", "macos")
        self.assert_one("states no minimum macOS version")

    def test_one_processor_s_minimum_does_not_cover_another_s(self):
        fake = self.library(self.root / "lib" / "libfake.dylib", archs=("arm64", "x86_64"))
        self.vtool(fake, "-arch", "x86_64", "-remove-build-version", "macos")
        problems = self.problems()
        self.assertIn("lib/libfake.dylib: x86_64: states no minimum macOS version", problems)

    def test_relative_loads_must_lead_to_a_listed_library_inside(self):
        fake = self.library(self.root / "lib" / "libfake.dylib")
        self.tool(fake)
        self.assertEqual(self.problems(), [])
        fake.rename(self.temporary / "libfake.dylib")
        self.assert_one("@loader_path/../lib/libfake.dylib")

    def test_a_relative_load_cannot_lead_outside(self):
        outside = self.library(self.temporary / "libfake.dylib",
                               "@loader_path/../../libfake.dylib")
        self.tool(outside)
        self.assert_one("@loader_path/../../libfake.dylib")

    def test_a_relative_load_may_not_leave_the_folder_and_come_back(self):
        # It works only while the folder keeps its name.
        name = "@loader_path/../../tools/lib/libfake.dylib"
        self.tool(self.library(self.root / "lib" / "libfake.dylib", name))
        problems = self.problems()
        self.assertTrue(any(p.startswith(f"bin/tool: loads {name}") for p in problems),
                        problems)

    def test_the_program_s_folder_is_no_starting_point_for_a_library(self):
        self.library(self.root / "lib" / "libfake.dylib")
        self.library(self.root / "lib" / "libuser.dylib",
                     "@loader_path/../lib/libuser.dylib", "-Wl,-needed_library,"
                     + str(self.library(self.temporary / "libfake.dylib",
                                        "@executable_path/../lib/libfake.dylib")))
        self.assert_one("lib/libuser.dylib", "depends on the program",
                        problems=self.problems({"libfake.dylib", "libuser.dylib"}))

    def test_a_program_may_start_from_its_own_folder(self):
        self.tool(self.library(self.root / "lib" / "libfake.dylib",
                               "@executable_path/../lib/libfake.dylib"))
        self.assertEqual(self.problems(), [])

    def module(self, *options):
        """A loadable module, as Python's extensions are: a library without a name
        of its own."""
        path = self.compile(self.root / "lib" / "module.so", *options, module=True)
        header = subprocess.check_output(["otool", "-h", str(path)], text=True)
        self.assertEqual(header.split()[-4], "8", "not a loadable module")
        return path

    def test_a_loadable_module_may_start_from_its_own_folder(self):
        fake = self.library(self.root / "lib" / "libfake.dylib",
                            "@loader_path/libfake.dylib")
        self.module(f"-Wl,-needed_library,{fake}", "-Wl,-rpath,@loader_path/..")
        self.assertEqual(self.problems(), [])

    def test_the_program_s_folder_is_no_starting_point_for_a_loadable_module(self):
        # From the module's own folder the path happens to lead to the library.
        fake = self.library(self.root / "lib" / "libfake.dylib",
                            "@executable_path/../lib/libfake.dylib")
        self.module(f"-Wl,-needed_library,{fake}")
        self.assert_one("lib/module.so", "depends on the program")

    def test_a_loadable_module_may_not_search_from_the_program_s_folder(self):
        self.module("-Wl,-rpath,@executable_path/../lib")
        self.assert_one("lib/module.so", "searches @executable_path/../lib",
                        "depends on the program")

    def test_search_paths_are_followed_and_must_be_relative_and_inside(self):
        fake = self.library(self.root / "lib" / "libfake.dylib", "@rpath/libfake.dylib")
        good = "-Wl,-rpath,@loader_path/../lib"
        self.tool(fake, options=(good,))
        self.assertEqual(self.problems(), [])
        for bad in ("/opt/homebrew/lib", str(self.root / "lib"),
                    "@loader_path/../../elsewhere", "lib"):
            with self.subTest(bad=bad):
                self.tool(fake, options=(good, f"-Wl,-rpath,{bad}"))
                self.assert_one(f"searches {bad}")

    def test_a_homebrew_install_name_is_reported(self):
        self.library(self.root / "lib" / "libfake.dylib",
                     "/opt/homebrew/lib/libfake.dylib")
        self.assert_one("/opt/homebrew/lib/libfake.dylib")

    def test_a_link_leading_outside_is_reported(self):
        outside = self.library(self.temporary / "libfake.dylib")
        (self.root / "lib" / "libfake.dylib").symlink_to(os.path.relpath(
            outside, self.root / "lib"))
        self.assert_one("outside")

    def test_links_must_be_relative_stay_inside_and_lead_somewhere(self):
        fake = self.library(self.root / "lib" / "libfake.dylib")
        link = self.root / "lib" / "link.dylib"
        for target, word in ((str(fake), "absolute"),
                             ("../../tools/lib/libfake.dylib", "outside"),
                             ("absent.dylib", "not there")):
            with self.subTest(target=target):
                link.unlink(missing_ok=True)
                link.symlink_to(target)
                self.assert_one("lib/link.dylib", word)

    @unittest.skipIf(os.getuid() == 0, "the administrator can read everything")
    def test_what_cannot_be_read_is_reported(self):
        hidden = self.root / "lib" / "hidden"
        self.library(hidden / "libfake.dylib", "/opt/homebrew/lib/libfake.dylib")
        hidden.chmod(0)
        self.addCleanup(hidden.chmod, 0o755)
        self.assert_one("lib/hidden", "cannot be read")
        hidden.chmod(0o755)
        fake = hidden / "libfake.dylib"
        fake.chmod(0)
        self.assert_one("lib/hidden/libfake.dylib", "cannot be read")

    @unittest.skipIf(os.getuid() == 0, "the administrator can read everything")
    def test_what_is_listed_but_cannot_be_asked_about_is_reported(self):
        closed = self.root / "lib" / "closed"
        self.library(closed / "libfake.dylib", "/opt/homebrew/lib/libfake.dylib")
        (closed / "inner").mkdir()
        (closed / "link").symlink_to("/opt/homebrew/lib")
        self.addCleanup(closed.chmod, 0o755)
        for mode in LISTABLE_BUT_CLOSED:
            with self.subTest(mode=oct(mode)):
                closed.chmod(mode)
                self.assertEqual(
                    sorted(self.problems()),
                    [f"lib/closed/{name}: cannot be read: Permission denied"
                     for name in ("inner", "libfake.dylib", "link")])

    def test_other_files_are_ignored_and_a_missing_folder_is_not(self):
        (self.root / "lib" / "notes.txt").write_text("/opt/homebrew/lib/x.dylib\n")
        (self.root / "lib" / "empty").write_bytes(b"")
        self.assertEqual(self.problems(), [])
        self.assertTrue(check.link_problems(self.temporary / "absent", self.ALLOWED))

    def test_the_command_reports_what_a_folder_lacks(self):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            status = check.main([str(self.root)])
        self.assertEqual(status, 1, output.getvalue())
        for name in ("bin/qemu-system-i386", "bin/qemu-img", "bin/debugfs", "bin/e2fsck",
                     "share/qemu/bios-256k.bin", "share/qemu/vgabios-stdvga.bin",
                     "python/bin/python3", "licences", "BUILT-FROM.json"):
            self.assertIn(name, output.getvalue())
        self.assertNotIn("no problems", output.getvalue())


class PrivateTests(unittest.TestCase):
    """check.py looks through every byte for what tells who built the files. The
    addresses are put together here so that this file holds none itself."""

    HOME = "/srv/people/j.smith"

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos private test ")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve() / "tools"
        (self.root / "share").mkdir(parents=True)
        self.file = self.root / "share" / "data.bin"

    def problems(self, content, name="jsmith", home=HOME):
        self.file.write_bytes(b"\x00\xfe" + content.encode() + b"\x00\x01")
        return check.private_problems(self.root, names=[name], homes=[home])

    def assert_reported(self, content, word, **settings):
        problems = self.problems(content, **settings)
        self.assertTrue(problems, content)
        self.assertTrue(all(p.startswith("share/data.bin: ") for p in problems), problems)
        self.assertIn(word, " ".join(problems), content)

    def test_ordinary_content_has_no_problems(self):
        for content in ("", "/var/empty/webos-tools/share/qemu", "/usr/local/share/",
                        "jsmithson /srv/people", "the Users manual", "/home/page"):
            with self.subTest(content=content):
                self.assertEqual(self.problems(content), [])

    def test_a_path_under_the_users_folder_is_reported(self):
        self.assert_reported("/Users" + "/someone/Library", "/Users")

    def test_an_encoded_path_under_the_users_folder_is_reported(self):
        self.assert_reported("/tmp/x/-Users" + "-someone-Documents/y", "encoded")

    def test_the_home_folder_is_reported_wherever_it_is(self):
        self.assert_reported(self.HOME + "/work", "home folder")
        for encoded in ("-srv-people-j.smith-work", "-srv-people-j-smith-work"):
            with self.subTest(encoded=encoded):
                self.assert_reported(encoded, "home folder")

    def test_the_account_name_is_reported_as_a_word(self):
        for content in ("built by jsmith.", "/jsmith/", "x-jsmith-y", "jsmith@host", "jsmith"):
            with self.subTest(content=content):
                self.assert_reported(content, "account name")

    def test_a_name_that_is_an_ordinary_word_counts_only_in_a_path_or_address(self):
        # The libraries and QEMU hold names such as these.
        for content in ("memory region owner", "Owner owners _owner ->owner",
                        "--owner=root", "owner_count", "name-has-no-owner", "g-name-owner",
                        "name-owner-changed", "/ownership/x", "%s: owner@", "the-owner@x"):
            with self.subTest(content=content):
                self.assertEqual(self.problems(content, name="owner"), [])
        for content in ("/volume/owner/x", "cache/owner", "built by owner@host"):
            with self.subTest(content=content):
                self.assert_reported(content, "account name", name="owner")

    def test_this_account_and_its_home_are_looked_for_unless_told_otherwise(self):
        account = pwd.getpwuid(os.getuid())
        self.file.write_bytes(account.pw_dir.encode())
        problems = check.private_problems(self.root)
        self.assertIn("home folder", " ".join(problems))
        self.file.write_bytes(f"{account.pw_name}@host".encode())
        self.assertIn("account name", " ".join(check.private_problems(self.root)))

    def test_every_file_and_link_is_looked_at(self):
        (self.root / "lib" / "pkgconfig").mkdir(parents=True)
        (self.root / "lib" / "pkgconfig" / "x.pc").write_text(
            "prefix=" + "/Users" + "/someone/prefix\n")
        (self.root / "lib" / "link").symlink_to("/Users" + "/someone/lib")
        found = " ".join(check.private_problems(self.root, names=[], homes=[]))
        self.assertIn("lib/pkgconfig/x.pc: ", found)
        self.assertIn("lib/link: ", found)

    @unittest.skipIf(os.getuid() == 0, "the administrator can read everything")
    def test_what_cannot_be_read_is_reported(self):
        self.file.write_bytes(b"")
        self.file.chmod(0)
        problems = check.private_problems(self.root, names=[], homes=[])
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("cannot be read", problems[0])
        self.file.chmod(0o644)
        (self.root / "share").chmod(0)
        self.addCleanup((self.root / "share").chmod, 0o755)
        problems = check.private_problems(self.root, names=[], homes=[])
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("cannot be read", problems[0])

    @unittest.skipIf(os.getuid() == 0, "the administrator can read everything")
    def test_what_is_listed_but_cannot_be_asked_about_is_reported(self):
        self.file.write_text("/Users" + "/someone/")
        (self.root / "share" / "inner").mkdir()
        (self.root / "share" / "link").symlink_to("/Users" + "/someone/lib")
        self.addCleanup((self.root / "share").chmod, 0o755)
        for mode in LISTABLE_BUT_CLOSED:
            with self.subTest(mode=oct(mode)):
                (self.root / "share").chmod(mode)
                self.assertEqual(
                    sorted(check.private_problems(self.root, names=[], homes=[])),
                    [f"share/{name}: cannot be read: Permission denied"
                     for name in ("data.bin", "inner", "link")])

    # A Windows path in an upstream docstring: about nobody.
    UPSTREAM = "('C:" + "/Users" + "/Barney') == ('C:', '/') x" + "-Users" + "-foo"

    def pinned(self, content, path="share/data.bin", **settings):
        """The problems of a file whose content is pinned as upstream's at `path`."""
        self.file.write_bytes(content.encode())
        return check.private_problems(
            self.root, upstream={path: digest(content.encode())},
            **{"names": ["jsmith"], "homes": [self.HOME], **settings})

    def test_upstream_text_is_let_through_in_the_very_same_file(self):
        self.assertEqual(self.pinned(self.UPSTREAM), [])
        found = " ".join(check.private_problems(self.root, names=[], homes=[]))
        self.assertIn("a path under /Users", found)
        self.assertIn("an encoded path under /Users", found)

    def test_upstream_text_in_a_changed_file_is_reported(self):
        self.pinned(self.UPSTREAM)
        self.file.write_bytes(self.UPSTREAM.encode() + b" ")
        problems = check.private_problems(
            self.root, names=[], homes=[],
            upstream={"share/data.bin": digest(self.UPSTREAM.encode())})
        self.assertEqual(len(problems), 2, problems)

    def test_upstream_text_at_another_place_is_reported(self):
        problems = self.pinned(self.UPSTREAM, path="share/other.bin")
        self.assertEqual(len(problems), 2, problems)

    def test_the_builder_is_never_let_through(self):
        home = "/Users" + "/jsmith"
        problems = self.pinned(f"{self.UPSTREAM} {home}/work", homes=[home])
        found = " ".join(problems)
        self.assertIn("the home folder's path", found)
        self.assertIn("the account name", found)
        self.assertNotIn("a path under /Users", found)

    def test_a_link_is_not_taken_for_a_pinned_file(self):
        target = "/Users" + "/someone/lib"
        (self.root / "share" / "link").symlink_to(target)
        problems = check.private_problems(self.root, names=[], homes=[],
                                          upstream={"share/link": digest(target.encode())})
        self.assertEqual(len(problems), 1, problems)

    def test_only_the_pinned_python_may_have_upstream_text(self):
        components = fetch.load(SOURCES)
        pins = check.upstream_text(components)
        self.assertEqual(pins, python_pin()["upstream_text"])
        self.assertTrue(pins)
        for path, value in pins.items():
            self.assertTrue(path.startswith("python/"), path)
            self.assertRegex(value, r"^[0-9a-f]{64}$", path)
        others = [{"name": "qemu", "upstream_text": {"python/y": "0" * 64}},
                  {"name": "python", "upstream_text": {"bin/qemu-img": "0" * 64,
                                                       "python/x": "1" * 64}}]
        self.assertEqual(check.upstream_text(others), {"python/x": "1" * 64})

    def test_a_file_name_that_tells_the_builder_is_reported_even_when_pinned(self):
        named = self.root / "share" / "by jsmith"
        named.write_bytes(b"data")
        for upstream in (None, {"share/by jsmith": digest(b"data")}):
            with self.subTest(upstream=upstream):
                problems = check.private_problems(self.root, names=["jsmith"], homes=[],
                                                  upstream=upstream)
                self.assertEqual(len(problems), 1, problems)
                self.assertIn("share/by jsmith: contains the account name", problems[0])

    def test_the_command_lets_pinned_upstream_text_through(self):
        path = self.root / "python" / "ntpath.py"
        path.parent.mkdir()
        path.write_text(self.UPSTREAM)
        sources = self.root.parent / "sources.json"
        sources.write_text(json.dumps([
            {**python_pin(), "upstream_text": {
                "python/ntpath.py": digest(self.UPSTREAM.encode())}}]))
        for content, reported in ((self.UPSTREAM, False), (self.UPSTREAM + " ", True)):
            with self.subTest(reported=reported):
                path.write_text(content)
                output = io.StringIO()
                with mock.patch.object(fetch, "SOURCES", sources), \
                        contextlib.redirect_stdout(output):
                    check.main([str(self.root)])
                self.assertEqual("PROBLEM python/ntpath.py: " in output.getvalue(),
                                 reported, output.getvalue())

    def test_the_command_runs_as_build_sh_calls_it(self):
        result = subprocess.run(
            ["/usr/bin/python3", "-I", "-B", str(ROOT / "scripts" / "tools" / "check.py"),
             str(self.root)], capture_output=True, text=True, timeout=120)
        self.assertIn("PROBLEM bin/qemu-img is missing", result.stdout, result.stderr)
        self.assertEqual((result.returncode, result.stderr), (1, ""))

    def test_the_command_looks_for_them_too(self):
        self.file.write_text("/Users" + "/someone/")
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            check.main([str(self.root)])
        self.assertIn("PROBLEM share/data.bin: ", output.getvalue())


# A small stand-in for each shipped library: {name: (the libraries it loads, code)}.
FIXTURE_LIBRARIES = {
    "libintl.8.dylib": ((), "int intl(void) { return 1; }"),
    "libpcre2-8.0.dylib": ((), "int pcre2(void) { return 2; }"),
    "libglib-2.0.0.dylib": (
        ("libintl.8.dylib", "libpcre2-8.0.dylib"),
        "int intl(void); int pcre2(void); int glib(void) { return intl() + pcre2() + 4; }"),
    "libslirp.0.dylib": (("libglib-2.0.0.dylib",),
                         "int glib(void); int slirp(void) { return glib() + 8; }"),
    "libpixman-1.0.dylib": ((), "int pixman(void) { return 16; }"),
}
# The stand-in QEMU reaches every library, two of them only through another one.
FIXTURE_QEMU = (
    ("libslirp.0.dylib", "libpixman-1.0.dylib"),
    '#include <stdio.h>\nint slirp(void); int pixman(void);\n'
    'int main(void) { printf("%d\\n", slirp() + pixman()); return 0; }')


class ToolsFixture:
    """A prefix of tiny programs and libraries that load each other by the prefix's
    own path, with stand-ins for the firmware and for Python."""

    def make_folders(self, temporary):
        self.temporary = Path(temporary).resolve()
        self.prefix = self.temporary / "prefix"
        self.tools = self.temporary / "The App" / "Tools"
        self.licences = self.tools.parent / "Licences"
        self.tools.parent.mkdir()
        self.components = fetch.load(SOURCES)

    def build_tools(self, **settings):
        for name, (loads, code) in FIXTURE_LIBRARIES.items():
            self.library(name, code, loads, **settings)
        self.program("qemu-system-i386", FIXTURE_QEMU[1], FIXTURE_QEMU[0], **settings)
        for name in ("qemu-img", "debugfs", "e2fsck"):
            self.program(name, **settings)

    def build_firmware(self):
        for name in check.FIRMWARE:
            path = self.prefix / "share" / "qemu" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(f"stand-in for {name}\n")

    def build_licences(self):
        """Stand-ins for the licence texts, pinned as sources.json would."""
        for name, spec in listed_texts(self.components):
            content = f"licence of {name}: {licences.text_name(spec)}\n"
            spec["sha256"] = digest(content.encode())
            path = self.prefix / "licences" / name / licences.text_name(spec)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content)

    def build_stamp(self):
        """What build.sh records about the prefix it has just filled."""
        (self.prefix / stamp.STAMP).unlink(missing_ok=True)
        stamp.write(self.prefix, {fetch.saved_name(record): record["sha256"]
                                  for _, record in fetch.archives(self.components)})

    def build_python(self, options=(), **settings):
        self.compile(self.prefix / PYTHON_PROGRAM, "int main(void) { return 0; }",
                     options=options, **settings)
        self.compile(self.prefix / PYTHON_MODULE, "int module(void) { return 0; }",
                     options=("-bundle", *options), **settings)
        for name in PYTHON_TEXTS:
            self.python_file(name, f"# stand-in for {name}\n")

    def python_component(self):
        return next(c for c in self.components if c["name"] == "python")

    def pin_python(self):
        """Pins what the prefix's python folder holds now, as sources.json would."""
        self.python_component()["unpacked"] = pinned_tree(
            files_under(self.prefix / "python", self.prefix))

    def python_file(self, name, content):
        path = self.prefix / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
        return path

    def compile(self, output, code, loads=(), minimum="13.0", options=()):
        output.parent.mkdir(parents=True, exist_ok=True)
        source = self.temporary / "fixture.c"
        source.write_text(code + "\n")
        # An absolute path in `loads` stays as it is.
        libraries = [str(self.prefix / "lib" / name) for name in loads]
        subprocess.run(
            ["clang", "-arch", "arm64", f"-mmacosx-version-min={minimum}", str(source),
             *libraries, "-Wl,-headerpad_max_install_names", *options, "-o", str(output)],
            check=True, capture_output=True)
        return output

    def library(self, name, code="int nothing(void) { return 0; }", loads=(),
                install_name=None, folder=None, options=(), **settings):
        path = (folder or self.prefix / "lib") / name
        return self.compile(path, code, loads, options=(
            "-dynamiclib", "-install_name", install_name or str(path), *options), **settings)

    def program(self, name, code="int main(void) { return 0; }", loads=(), **settings):
        return self.compile(self.prefix / "bin" / name, code, loads, **settings)


@unittest.skipUnless(shutil.which("clang"), "needs clang")
class BundleTests(ToolsFixture, unittest.TestCase):
    """bundle.py puts built tools into an app."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos bundle test ")
        self.addCleanup(temporary.cleanup)
        self.make_folders(temporary.name)
        self.build_tools()
        self.build_python()
        self.build_firmware()
        self.build_licences()
        self.pin_python()

    def bundle(self, tools=None, prefix=None, stamped=True):
        """Bundles the prefix, as if build.sh had just made it unless not `stamped`."""
        if stamped:
            self.build_stamp()
        bundle.bundle(prefix or self.prefix, tools or self.tools, self.licences,
                      self.components)

    def assert_refused(self, *words):
        with self.assertRaises(bundle.BundleError) as raised:
            self.bundle()
        for word in words:
            self.assertIn(word, str(raised.exception))
        self.assertFalse(self.tools.exists(), "something was left behind")
        self.assertFalse(self.licences.exists(), "licence texts were left behind")

    def a_text(self):
        return self.prefix / "licences" / "seabios" / next(
            licences.text_name(spec) for name, spec in listed_texts(self.components)
            if name == "seabios")

    def test_each_licence_text_is_copied_into_its_component_s_folder(self):
        self.bundle()
        self.assertEqual(self.files(self.licences), self.files(self.prefix / "licences"))
        self.assertEqual(sorted(p.name for p in self.licences.iterdir()),
                         sorted(VERSIONS_AND_LICENCES))

    def test_what_else_the_prefix_keeps_with_the_texts_is_not_shipped(self):
        (self.prefix / "licences" / "seabios" / "notes.txt").write_text("mine")
        (self.prefix / "licences" / "stale").mkdir()
        self.bundle()
        self.assertFalse((self.licences / "seabios" / "notes.txt").exists())
        self.assertFalse((self.licences / "stale").exists())

    def assert_stale(self, *words):
        with self.assertRaises(bundle.BundleError) as raised:
            self.bundle(stamped=False)
        for word in (*words, "build the prefix again with scripts/tools/build.sh"):
            self.assertIn(word, str(raised.exception))
        self.assertFalse(self.tools.exists(), "something was left behind")
        self.assertFalse(self.licences.exists(), "licence texts were left behind")

    def test_a_prefix_without_a_stamp_is_refused_whatever_else_it_holds(self):
        # As every prefix made before there were stamps, with its texts added later.
        self.assert_stale("BUILT-FROM.json")

    def test_a_prefix_built_from_another_source_than_the_pinned_one_is_refused(self):
        for name, archive in (("pixman", "pixman-0.46.4.tar.gz"),
                              ("qemu", "qemu-11.1.3.tar.xz"),
                              ("openssl", "openssl-3.5.9.tar.gz")):
            with self.subTest(name=name):
                self.components = fetch.load(SOURCES)
                self.build_licences()
                self.pin_python()
                self.build_stamp()
                for component in self.components:
                    for record in (component, *component.get("includes", [])):
                        saved = fetch.saved_name(record)
                        if saved == archive:
                            record["sha256"] = "0" * 64
                self.assert_stale(archive)

    def test_a_built_file_replaced_after_the_build_is_refused(self):
        changes = {
            "bin/qemu-img": lambda: self.program("qemu-img", "int main(void) { return 1; }"),
            "lib/libpixman-1.0.dylib": lambda: self.library(
                "libpixman-1.0.dylib", "int pixman(void) { return 99; }"),
            "share/qemu/bios-256k.bin": lambda: (
                self.prefix / "share/qemu/bios-256k.bin").write_text("older firmware")}
        for name, change in changes.items():
            with self.subTest(name=name):
                self.build_stamp()
                change()
                self.assert_stale(name)

    def test_a_file_the_stamp_does_not_name_is_not_shipped(self):
        self.build_stamp()
        path = self.prefix / "BUILT-FROM.json"
        recorded = json.loads(path.read_text())
        del recorded["files"]["share/qemu/efi-pcnet.rom"]
        path.write_text(json.dumps(recorded))
        self.assert_stale("share/qemu/efi-pcnet.rom")

    def test_the_stamp_is_not_shipped(self):
        self.bundle()
        self.assertEqual([p for folder in (self.tools, self.licences)
                          for p in folder.rglob("BUILT-FROM.json")], [])

    def test_a_prefix_without_a_licence_text_is_refused(self):
        self.a_text().unlink()
        self.assert_refused("seabios", "build.sh")

    def test_a_prefix_without_any_licence_texts_is_refused(self):
        shutil.rmtree(self.prefix / "licences")
        self.assert_refused("build.sh")

    def test_a_changed_licence_text_is_refused(self):
        self.a_text().write_text("another licence")
        self.assert_refused("seabios", "not the listed text")

    def test_a_licence_text_that_is_a_link_is_refused(self):
        text = self.a_text()
        elsewhere = self.temporary / "elsewhere"
        elsewhere.write_bytes(text.read_bytes())
        text.unlink()
        text.symlink_to(elsewhere)
        self.assert_refused("link")

    def test_the_two_folders_must_be_apart(self):
        self.build_stamp()
        for texts in (self.tools, self.tools / "Licences", self.tools.parent):
            with self.subTest(texts=texts), self.assertRaises(bundle.BundleError):
                bundle.bundle(self.prefix, self.tools, texts, self.components)
            self.assertFalse(self.tools.exists())

    def test_a_licences_folder_in_use_is_refused_and_left_alone(self):
        self.licences.mkdir()
        (self.licences / "kept").write_text("kept")
        with self.assertRaisesRegex(bundle.BundleError, "new folder"):
            self.bundle()
        self.assertEqual([p.name for p in self.licences.iterdir()], ["kept"])
        self.assertFalse(self.tools.exists())

    def test_the_listing_says_nothing_about_where_sources_are(self):
        self.bundle()
        listing = json.loads((self.tools / "COMPONENTS.json").read_text())
        for name, entry in listing.items():
            self.assertLessEqual(set(entry), {"name", "version", "licence", "includes"},
                                 name)
        self.assertEqual({tuple(sorted(i))
                          for i in listing[PYTHON_PROGRAM]["includes"]},
                         {("licence", "name", "version")})

    def files(self, folder):
        return {path.relative_to(folder).as_posix(): path.read_bytes()
                for path in folder.rglob("*") if path.is_file()}

    def compiled(self):
        return [name for name in shipped_files()
                if name.startswith(("bin/", "lib/")) or name in (PYTHON_PROGRAM,
                                                                 PYTHON_MODULE)]

    def loads(self, file):
        lines = subprocess.check_output(["otool", "-L", str(file)], text=True).splitlines()
        return [line.split(" (")[0].strip() for line in lines[1:]
                if not line.strip().startswith(("/usr/lib/", "/System/"))]

    def verify(self, file):
        result = subprocess.run(["codesign", "--verify", "--strict", str(file)],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, f"{file}: {result.stderr}")

    def test_exactly_the_programs_libraries_firmware_and_python_are_copied(self):
        # What else a prefix holds is not shipped.
        self.library("libgio-2.0.0.dylib", loads=("libglib-2.0.0.dylib",))
        self.program("qemu-nbd")
        (self.prefix / "include").mkdir()
        (self.prefix / "include" / "glib.h").write_text("")
        (self.prefix / "share" / "qemu" / "edk2-i386-code.fd").write_text("")
        self.bundle()
        self.assertEqual(sorted(self.files(self.tools)),
                         sorted([*shipped_files(), "COMPONENTS.json"]))
        for name in check.FIRMWARE:
            copy = self.tools / "share" / "qemu" / name
            self.assertEqual(copy.read_text(), f"stand-in for {name}\n")
            self.assertEqual(copy.stat().st_mode & 0o777, 0o644, name)
        for name in self.compiled():
            self.assertEqual((self.tools / name).stat().st_mode & 0o777, 0o755, name)
        for name in PYTHON_TEXTS:
            self.assertEqual((self.tools / name).read_bytes(),
                             (self.prefix / name).read_bytes(), name)
            self.assertEqual((self.tools / name).stat().st_mode & 0o777, 0o644, name)

    def test_the_program_runs_from_a_folder_with_a_space_once_the_prefix_is_gone(self):
        self.bundle()
        self.prefix.rename(self.temporary / "gone")
        qemu = self.tools / "bin" / "qemu-system-i386"
        self.assertIn(" ", str(qemu))
        result = subprocess.run([str(qemu)], capture_output=True, text=True, timeout=60)
        self.assertEqual((result.returncode, result.stdout), (0, "31\n"), result.stderr)

    def test_loads_are_rewritten_to_start_from_the_loading_file(self):
        self.bundle()
        self.assertEqual(sorted(self.loads(self.tools / "bin" / "qemu-system-i386")),
                         ["@loader_path/../lib/libpixman-1.0.dylib",
                          "@loader_path/../lib/libslirp.0.dylib"])
        # A library's own install name is listed first.
        self.assertEqual(sorted(self.loads(self.tools / "lib" / "libglib-2.0.0.dylib")),
                         ["@loader_path/libglib-2.0.0.dylib", "@loader_path/libintl.8.dylib",
                          "@loader_path/libpcre2-8.0.dylib"])

    def test_the_result_passes_both_checks(self):
        self.bundle()
        self.assertEqual(check.link_problems(self.tools, check.ALLOWED), [])
        self.assertEqual(check.private_problems(self.tools), [])

    def test_every_compiled_file_has_a_strict_signature(self):
        # The linker usually signs what it makes, which would hide a missing signature.
        self.build_tools(options=("-Wl,-no_adhoc_codesign",))
        for name in self.compiled():
            if not name.startswith("python/"):  # Python's are shipped as they are
                unsigned = subprocess.run(
                    ["codesign", "--verify", str(self.prefix / name)], capture_output=True)
                self.assertNotEqual(unsigned.returncode, 0, name)
        self.bundle()
        for name in self.compiled():
            self.verify(self.tools / name)

    def test_extended_attributes_do_not_come_along(self):
        # QEMU's installer adds an icon as a resource fork, which fails a strict check.
        # This program has no load to rewrite, which could drop the attribute by chance.
        program = self.prefix / "bin" / "e2fsck"
        subprocess.run(["xattr", "-w", "com.apple.ResourceFork", "icon", str(program)],
                       check=True)
        self.bundle()
        copy = self.tools / "bin" / "e2fsck"
        self.assertNotIn("com.apple.ResourceFork",
                         subprocess.check_output(["xattr", str(copy)], text=True))
        self.verify(copy)

    def test_every_file_is_listed_with_its_component(self):
        self.bundle()
        listing = json.loads((self.tools / "COMPONENTS.json").read_text())
        self.assertEqual(sorted(listing),
                         sorted(set(self.files(self.tools)) - {"COMPONENTS.json"}))
        pins = {c["name"]: c for c in self.components}
        for file, component in (("bin/qemu-img", "qemu"), ("bin/e2fsck", "e2fsprogs"),
                                ("lib/libintl.8.dylib", "gettext"),
                                ("lib/libglib-2.0.0.dylib", "glib"),
                                ("share/qemu/keymaps/en-us", "qemu")):
            self.assertEqual(listing[file], {"name": component,
                                             "version": pins[component]["version"],
                                             "licence": pins[component]["licence"]}, file)
        for file in (PYTHON_MODULE, *PYTHON_TEXTS):
            self.assertEqual(listing[file], {"name": "python",
                                             "version": pins["python"]["version"],
                                             "licence": pins["python"]["licence"]}, file)

    def test_a_file_with_no_component_is_refused(self):
        self.components = [c for c in self.components if c["name"] != "pixman"]
        self.assert_refused("lib/libpixman-1.0.dylib", "no component")

    def test_a_file_that_two_components_claim_is_refused(self):
        self.components.append({**self.components[0], "name": "other",
                                "files": ["lib/libslirp*"]})
        self.assert_refused("lib/libslirp.0.dylib", "libslirp", "other")

    def test_a_prefix_without_one_of_the_programs_or_firmware_files_is_refused(self):
        for name in ("bin/e2fsck", "share/qemu/kvmvapic.bin", "lib/libintl.8.dylib"):
            with self.subTest(name=name):
                (self.prefix / name).rename(self.temporary / "aside")
                self.assert_refused(name.rsplit("/", 1)[-1])
                (self.temporary / "aside").rename(self.prefix / name)

    def test_a_program_that_is_not_compiled_is_refused(self):
        (self.prefix / "bin" / "debugfs").write_text("#!/bin/sh\n")
        self.assert_refused("bin/debugfs")

    def test_loads_that_are_relative_already_are_kept(self):
        # As scripts/tools/build.sh leaves them.
        for name, (loads, code) in FIXTURE_LIBRARIES.items():
            self.library(name, code, loads, install_name=f"@loader_path/{name}")
        # Written another way, but it already starts from the loading file.
        pixman = "libpixman-1.0.dylib"
        self.library(pixman, FIXTURE_LIBRARIES[pixman][1],
                     install_name=f"@loader_path/../lib/{pixman}")
        relative = ["-change", "@loader_path/libslirp.0.dylib",
                    "@loader_path/../lib/libslirp.0.dylib"]
        qemu = self.program("qemu-system-i386", FIXTURE_QEMU[1], FIXTURE_QEMU[0])
        subprocess.run(["install_name_tool", *relative, str(qemu)], check=True,
                       capture_output=True)
        subprocess.run(["codesign", "--force", "--sign", "-", str(qemu)], check=True,
                       capture_output=True)
        self.prefix.rename(self.temporary / "moved prefix")
        self.prefix = self.temporary / "moved prefix"
        before = {name: self.loads(self.prefix / name) for name in self.compiled()}
        self.bundle()
        self.assertEqual({name: self.loads(self.tools / name) for name in self.compiled()},
                         before)
        result = subprocess.run([str(self.tools / "bin" / "qemu-system-i386")],
                                capture_output=True, text=True, timeout=60)
        self.assertEqual(result.stdout, "31\n", result.stderr)

    def test_the_prefix_may_be_named_through_a_link(self):
        link = self.temporary / "link to prefix"
        link.symlink_to(self.prefix)
        self.bundle(prefix=link)
        self.assertEqual(check.link_problems(self.tools, check.ALLOWED), [])

    def test_the_prefix_is_left_as_it_was(self):
        self.build_stamp()
        before = self.files(self.prefix)
        self.bundle(stamped=False)
        self.assertEqual(self.files(self.prefix), before)

    def test_a_load_from_elsewhere_is_not_swapped_for_a_namesake_in_the_prefix(self):
        for install_name in ("/opt/homebrew/opt/pixman/lib/libpixman-1.0.dylib",
                             "@loader_path/../../elsewhere/libpixman-1.0.dylib",
                             "@rpath/libpixman-1.0.dylib"):
            with self.subTest(install_name=install_name):
                other = self.library("libpixman-1.0.dylib", FIXTURE_LIBRARIES[
                    "libpixman-1.0.dylib"][1], folder=self.temporary / "elsewhere",
                    install_name=install_name)
                self.program("qemu-system-i386", FIXTURE_QEMU[1],
                             ("libslirp.0.dylib", other))
                self.assert_refused("bin/qemu-system-i386", install_name)

    def test_a_library_that_is_not_one_of_the_shipped_ones_is_refused(self):
        self.library("libextra.dylib")
        self.program("qemu-img", "int nothing(void); int main(void) { return nothing(); }",
                     ("libextra.dylib",))
        self.components[0]["files"].append("lib/libextra.dylib")
        self.assert_refused("libextra.dylib", "not on the list")

    def test_a_symbolic_link_in_the_prefix_is_not_followed(self):
        outside = self.temporary / "outside"
        outside.mkdir()
        for name in ("lib/libpixman-1.0.dylib", "share/qemu/bios-256k.bin", "share/qemu"):
            with self.subTest(name=name):
                path = self.prefix / name
                aside = outside / path.name
                path.rename(aside)
                path.symlink_to(aside)
                self.assert_refused(name.rsplit("/", 1)[-1])
                path.unlink()
                aside.rename(path)

    def test_a_result_that_fails_the_link_check_is_not_left_behind(self):
        self.library("libpixman-1.0.dylib", FIXTURE_LIBRARIES["libpixman-1.0.dylib"][1],
                     minimum="14.0")
        self.assert_refused("lib/libpixman-1.0.dylib", "needs macOS 14.0")
        self.assertEqual(list(self.tools.parent.iterdir()), [])

    def test_a_result_that_tells_who_built_it_is_not_left_behind(self):
        firmware = self.prefix / "share" / "qemu" / "bios-256k.bin"
        firmware.write_text("/Users" + "/someone/qemu/pc-bios\n")
        self.assert_refused("share/qemu/bios-256k.bin", "/Users")
        self.assertEqual(list(self.tools.parent.iterdir()), [])

    def test_an_empty_destination_is_used_and_left_empty_after_a_failure(self):
        self.tools.mkdir()
        neighbour = self.tools.parent / "neighbour"
        neighbour.write_text("kept")
        firmware = self.prefix / "share" / "qemu" / "bios-256k.bin"
        firmware.write_text("/Users" + "/someone/\n")
        with self.assertRaises(bundle.BundleError):
            self.bundle()
        self.assertEqual(list(self.tools.iterdir()), [])
        self.assertEqual(neighbour.read_text(), "kept")
        firmware.write_text("clean\n")
        self.bundle()
        self.assertTrue((self.tools / "COMPONENTS.json").is_file())

    def test_a_destination_with_content_is_refused_and_left_alone(self):
        self.tools.mkdir()
        (self.tools / "kept").write_text("kept")
        with self.assertRaisesRegex(bundle.BundleError, "empty or new folder"):
            self.bundle()
        self.assertEqual(self.files(self.tools), {"kept": b"kept"})

    def test_a_destination_that_is_a_file_or_a_link_is_refused(self):
        empty = self.temporary / "empty"
        empty.mkdir()
        self.tools.symlink_to(empty)
        with self.assertRaisesRegex(bundle.BundleError, "empty or new folder"):
            self.bundle()
        self.assertTrue(self.tools.is_symlink())
        self.assertEqual(list(empty.iterdir()), [])
        self.tools.unlink()
        self.tools.write_text("kept")
        with self.assertRaisesRegex(bundle.BundleError, "empty or new folder"):
            self.bundle()
        self.assertEqual(self.tools.read_text(), "kept")

    def test_python_s_programs_stay_programs(self):
        script = self.python_file("python/lib/python3.12/cgi.py", "#!/usr/bin/env python\n")
        script.chmod(0o755)
        self.pin_python()
        self.bundle()
        self.assertEqual(script.read_bytes(),
                         (self.tools / "python/lib/python3.12/cgi.py").read_bytes())
        self.assertEqual((self.tools / "python/lib/python3.12/cgi.py").stat().st_mode
                         & 0o777, 0o755)

    def test_a_file_added_to_python_is_refused(self):
        for name in ("python/lib/python3.12/site-packages/sitecustomize.py",
                     "python/lib/python3.12/.DS_Store", "python/lib/python3.12/stray.pyc",
                     "python/lib/python3.12/json/__pycache__/b.pyc",
                     "python/__pycache__/a.pyc", "python/extra/deeper/file"):
            with self.subTest(name=name):
                path = self.python_file(name, "added\n")
                self.assert_refused("python: is not the pinned Python")
                path.unlink()
        self.bundle()

    def test_a_file_missing_from_python_is_refused(self):
        for name in (*PYTHON_TEXTS, PYTHON_MODULE):
            with self.subTest(name=name):
                (self.prefix / name).rename(self.temporary / "aside")
                self.assert_refused("python: is not the pinned Python")
                (self.temporary / "aside").rename(self.prefix / name)

    def test_a_changed_python_file_is_refused(self):
        for name in (*PYTHON_TEXTS, PYTHON_PROGRAM, PYTHON_MODULE):
            with self.subTest(name=name):
                path = self.prefix / name
                content = path.read_bytes()
                path.write_bytes(content + b"#")
                self.assert_refused("python: is not the pinned Python")
                path.write_bytes(content)

    def test_a_changed_compiled_file_is_not_signed_and_taken(self):
        # Changed after signing: signing it again would make it look whole.
        path = self.prefix / PYTHON_MODULE
        content = bytearray(path.read_bytes())
        content[content.index(b"__TEXT") + 1] ^= 0x20
        path.write_bytes(content)
        broken = subprocess.run(["codesign", "--verify", "--strict", str(path)],
                                capture_output=True)
        self.assertNotEqual(broken.returncode, 0)
        self.assert_refused("python: is not the pinned Python", PYTHON_MODULE)
        self.assertEqual(path.read_bytes(), content)

    def test_a_pinned_compiled_file_without_a_signature_is_refused(self):
        self.build_python(options=("-Wl,-no_adhoc_codesign",))
        self.pin_python()
        self.assert_refused(f"{PYTHON_PROGRAM}: has no valid signature",
                            f"{PYTHON_MODULE}: has no valid signature")

    def test_what_is_no_ordinary_file_in_python_is_refused(self):
        os.mkfifo(self.prefix / "python" / "lib" / "pipe")
        self.assert_refused("python/lib/pipe")

    def test_python_without_a_content_pin_is_refused(self):
        del self.python_component()["unpacked"]
        self.assert_refused("sources.json does not pin")

    def test_a_prefix_without_python_is_refused(self):
        (self.prefix / PYTHON_PROGRAM).rename(self.temporary / "aside")
        self.assert_refused(PYTHON_PROGRAM)
        (self.prefix / "python").rename(self.temporary / "python aside")
        self.assert_refused(PYTHON_PROGRAM)

    def test_a_python_file_with_no_component_is_refused(self):
        self.components = [c for c in self.components if c["name"] != "python"]
        self.assert_refused("python/", "no component")

    def test_a_symbolic_link_in_python_is_not_followed(self):
        outside = self.temporary / "outside"
        outside.mkdir()
        (outside / "secret.py").write_text("kept\n")
        library = self.prefix / "python" / "lib" / "python3.12"
        for name, target in (("linked.py", outside / "secret.py"),
                             ("linked folder", outside),
                             ("dangling.py", outside / "absent"),
                             ("within.py", Path("os.py"))):
            with self.subTest(name=name):
                (library / name).symlink_to(target)
                self.assert_refused(name, "link")
                (library / name).unlink()
        python = self.prefix / "python"
        python.rename(outside / "python")
        python.symlink_to(outside / "python")
        self.assert_refused("python", "link")

    @unittest.skipIf(os.getuid() == 0, "the administrator can read everything")
    def test_a_python_folder_that_cannot_be_listed_is_refused(self):
        folder = self.prefix / "python" / "lib" / "python3.12" / "json"
        folder.chmod(0)
        self.addCleanup(folder.chmod, 0o755)
        self.assert_refused("json")

    def test_a_signed_python_file_is_left_byte_for_byte(self):
        # The linker signs these; signing again would make them differ from the
        # pin.
        self.bundle()
        for name in (PYTHON_PROGRAM, PYTHON_MODULE):
            self.assertEqual((self.tools / name).read_bytes(),
                             (self.prefix / name).read_bytes(), name)

    def test_a_python_module_that_does_not_stand_on_its_own_is_refused(self):
        outside = self.library("liboutside.dylib", folder=self.temporary / "elsewhere")
        self.compile(self.prefix / PYTHON_MODULE,
                     "int nothing(void); int module(void) { return nothing(); }",
                     (outside,), options=("-bundle",))
        self.pin_python()
        self.assert_refused(PYTHON_MODULE, "liboutside.dylib")

    def test_the_interpreter_is_listed_with_what_is_built_into_it(self):
        self.bundle()
        listing = json.loads((self.tools / "COMPONENTS.json").read_text())
        pin = python_pin()
        self.assertIn("openssl", [library["name"] for library in pin["includes"]])
        built_in = [{field: library[field] for field in ("name", "version", "licence")}
                    for library in pin["includes"]]
        self.assertEqual(listing[PYTHON_PROGRAM],
                         {"name": "python", "version": pin["version"],
                          "licence": pin["licence"], "includes": built_in})
        self.assertEqual([name for name, entry in listing.items() if "includes" in entry],
                         [PYTHON_PROGRAM])

    def pin_upstream_text(self, content):
        name = "python/lib/python3.12/ntpath.py"
        self.python_component()["upstream_text"] = {name: digest(content.encode())}
        path = self.python_file(name, content)
        self.pin_python()
        return path

    def test_pinned_upstream_text_is_let_through_only_unchanged(self):
        text = "'C:" + "/Users" + "/Barney'\n"
        path = self.pin_upstream_text(text)
        self.bundle()
        self.assertEqual((self.tools / "python/lib/python3.12/ntpath.py").read_text(), text)
        shutil.rmtree(self.tools)
        shutil.rmtree(self.licences)
        path.write_text(text + "# changed\n")
        self.pin_python()  # even as part of the pinned folder, the text is not
        self.assert_refused("ntpath.py", "/Users")

    def test_the_builder_s_home_is_refused_even_in_a_pinned_file(self):
        self.pin_upstream_text(pwd.getpwuid(os.getuid()).pw_dir + "/work\n")
        self.assert_refused("ntpath.py", "home folder")

    def test_the_command_bundles_as_build_app_calls_it(self):
        # A copy of the scripts, beside a sources.json that pins the stand-ins.
        scripts = self.temporary / "scripts"
        scripts.mkdir()
        for name in ("bundle.py", "check.py", "fetch.py", "licences.py", "stamp.py"):
            shutil.copy2(ROOT / "scripts" / "tools" / name, scripts / name)
        (scripts / "sources.json").write_text(json.dumps(self.components))
        self.build_stamp()
        command = ["/usr/bin/python3", "-I", "-B", str(scripts / "bundle.py"),
                   str(self.prefix), str(self.tools), str(self.licences)]
        result = subprocess.run(command, capture_output=True, text=True, timeout=120)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((self.tools / "COMPONENTS.json").is_file())
        again = subprocess.run(command, capture_output=True, text=True, timeout=120)
        self.assertEqual(again.returncode, 1, again.stdout + again.stderr)
        self.assertIn("ERROR: ", again.stderr)
        self.assertNotIn("Traceback", again.stderr)


class AppAuditTests(unittest.TestCase):
    """The two app audits refuse files that look like disks or ROMs. The bundled
    firmware is let through by its exact place, and nothing else is."""

    TOOLS = "Contents/Resources/Tools/share/qemu"
    REFUSED = (f"{TOOLS}/other.bin", f"{TOOLS}/keymaps/bios-256k.bin",
               "Contents/Resources/bios-256k.bin",
               "Contents/Resources/Tools/lib/kvmvapic.bin", f"{TOOLS}/bios-256k.qcow2")

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos audit test ")
        self.addCleanup(temporary.cleanup)
        self.app = Path(temporary.name).resolve() / "Test.app"
        executable = self.app / "Contents" / "MacOS" / "WebOSEmulator"
        executable.parent.mkdir(parents=True)
        executable.write_text("not a program")
        (self.app / "Contents" / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "io.github.heartu2.webosonmac",
            "CFBundleShortVersionString": "0.2.0",
            "CFBundleExecutable": "WebOSEmulator"}))
        for name in check.FIRMWARE:
            self.add(f"{self.TOOLS}/{name}")

    def add(self, name):
        path = self.app / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("x")
        return path

    def refused_by_the_artifact_audit(self):
        inspect = runpy.run_path(str(ROOT / "scripts" / "audit-artifact.py"))["inspect"]
        start = "forbidden image/private/generated payload: "
        return [p[len(start):] for p in inspect(self.app)["problems"] if p.startswith(start)]

    def accepted_by_the_distribution_check(self):
        result = subprocess.run(
            [sys.executable, "-B", str(ROOT / "tests" / "distribution.py"), str(self.app)],
            capture_output=True, text=True, timeout=120)
        checks = {c["name"]: c["pass"] for c in json.loads(result.stdout)["checks"]}
        return checks["no vendor disks, archives, generated ROMs or packages"]

    def test_the_bundled_firmware_is_accepted(self):
        self.assertEqual(self.refused_by_the_artifact_audit(), [])
        self.assertTrue(self.accepted_by_the_distribution_check())

    def test_nothing_else_of_these_kinds_is(self):
        for name in self.REFUSED:
            with self.subTest(name=name):
                path = self.add(name)
                self.assertEqual(self.refused_by_the_artifact_audit(), [name])
                self.assertFalse(self.accepted_by_the_distribution_check())
                path.unlink()


class UpstreamTextAuditTests(unittest.TestCase):
    """The artifact audit refuses a path under /Users in any file, except in the
    pinned Python's own files as long as they are the very same."""

    TEXT = "'C:" + "/Users" + "/Barney') == ('C:', '/')\n"
    NAME = "Contents/Resources/Tools/python/lib/python3.12/ntpath.py"
    START = "personal build path in payload: "

    def setUp(self):
        AppAuditTests.setUp(self)
        self.namespace = runpy.run_path(str(ROOT / "scripts" / "audit-artifact.py"))

    TOOLS = AppAuditTests.TOOLS
    add = AppAuditTests.add

    def reported(self, pinned):
        inspect = self.namespace["inspect"]
        inspect.__globals__["UPSTREAM"] = pinned
        return [p[len(self.START):] for p in inspect(self.app)["problems"]
                if p.startswith(self.START)]

    def test_the_audit_uses_the_pins_in_sources_json(self):
        self.assertEqual(self.namespace["UPSTREAM"],
                         {f"Contents/Resources/Tools/{name}": value
                          for name, value in python_pin()["upstream_text"].items()})

    def test_pinned_upstream_text_is_accepted_only_unchanged_and_in_place(self):
        path = self.add(self.NAME)
        path.write_text(self.TEXT)
        pinned = {self.NAME: digest(self.TEXT.encode())}
        self.assertEqual(self.reported({}), [self.NAME])
        self.assertEqual(self.reported(pinned), [])
        other = self.add("Contents/Resources/other.py")
        other.write_text(self.TEXT)
        self.assertEqual(self.reported(pinned), ["Contents/Resources/other.py"])
        other.unlink()
        path.write_text(self.TEXT + " ")
        self.assertEqual(self.reported(pinned), [self.NAME])


class CollectTests(unittest.TestCase):
    """licences.py takes the listed licence texts out of the pinned archives."""

    SOURCE = b"/* a notice\n * of two lines */\nint code;\n"

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos licence test ")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name).resolve()
        self.sources = self.temporary / "sources"
        self.sources.mkdir()
        self.prefix = self.temporary / "a prefix"
        lib = self.archive("lib-1.tar.gz",
                           {"lib-1/COPYING": b"terms\n", "lib-1/src/a.c": self.SOURCE},
                           links={"lib-1/LINK": "COPYING"})
        inner = self.archive("inner-2.tar.gz", {"inner-2/LICENSE": b"inner terms\n"})
        self.texts = [self.text("lib-1/COPYING", b"terms\n"),
                      self.text("lib-1/src/a.c", b"/* a notice\n * of two lines */\n",
                                lines=2)]
        self.components = [{
            "name": "lib", "version": "1", "licence": "MIT", "files": ["bin/lib"],
            **lib, "licence_files": self.texts,
            "includes": [{"name": "inner", "version": "2", "licence": "ISC", **inner,
                          "licence_files": [self.text("inner-2/LICENSE",
                                                      b"inner terms\n")]}]}]

    def archive(self, name, files, links=()):
        path = self.sources / name
        with tarfile.open(path, "w:gz") as tar:
            for member, content in files.items():
                info = tarfile.TarInfo(member)
                info.size = len(content)
                tar.addfile(info, io.BytesIO(content))
            for member, target in dict(links).items():
                info = tarfile.TarInfo(member)
                info.type, info.linkname = tarfile.SYMTYPE, target
                tar.addfile(info)
        return {"url": f"https://example.invalid/{name}",
                "sha256": digest(path.read_bytes())}

    def text(self, member, content, **fields):
        return {"member": member, "sha256": digest(content), **fields}

    def collect(self):
        licences.collect(self.sources, self.prefix, self.components)

    def assert_refused(self, *words):
        with self.assertRaises(licences.Unusable) as raised:
            self.collect()
        for word in words:
            self.assertIn(word, str(raised.exception))
        self.assertEqual([p for p in self.prefix.rglob("*")] if self.prefix.exists()
                         else [], [], "something was left behind")

    def test_the_listed_texts_are_written_under_each_name(self):
        self.collect()
        folder = self.prefix / "licences"
        self.assertEqual(files_under(folder, folder), {
            "lib/lib-1/COPYING": b"terms\n",
            "lib/lib-1/src/a.c.header.txt": b"/* a notice\n * of two lines */\n",
            "inner/inner-2/LICENSE": b"inner terms\n"})
        self.assertEqual(licences.text_problems(folder, self.components), [])
        self.assertEqual([p.name for p in self.prefix.iterdir()], ["licences"])

    def test_collected_notices_are_not_asked_of_an_archive(self):
        self.texts.append({"notices": "collected-notices.txt", "build": "lib",
                           "sha256": "0" * 64})
        self.collect()
        folder = self.prefix / "licences"
        self.assertEqual(licences.text_problems(folder, self.components),
                         ["licences/lib/collected-notices.txt: the licence text is "
                          "missing"])

    def test_an_archive_that_is_not_the_pinned_one_is_refused(self):
        (self.sources / "inner-2.tar.gz").write_bytes(b"changed")
        self.assert_refused("inner-2.tar.gz", "not the pinned")

    def test_a_missing_archive_is_refused(self):
        (self.sources / "inner-2.tar.gz").unlink()
        self.assert_refused("inner-2.tar.gz")

    def test_a_text_the_archive_lacks_is_refused(self):
        self.texts[0]["member"] = "lib-1/LICENCE"
        self.assert_refused("lib-1.tar.gz", "lib-1/LICENCE")

    def test_a_link_is_not_followed(self):
        self.texts[0]["member"] = "lib-1/LINK"
        self.assert_refused("lib-1/LINK", "ordinary file")

    def test_a_text_with_another_sum_is_refused_and_the_sum_told(self):
        self.texts[0]["sha256"] = "0" * 64
        self.assert_refused("lib-1/COPYING", digest(b"terms\n"))

    def test_an_excerpt_longer_than_its_file_is_refused(self):
        self.texts[1]["lines"] = 9
        self.assert_refused("a.c", "9 lines")

    def test_a_name_that_leaves_the_folder_is_refused(self):
        for member in ("lib-1/../../escape", "/etc/hosts", "COPYING", "lib-1//x"):
            with self.subTest(member=member):
                self.texts[0]["member"] = member
                self.assert_refused("name")
        self.assertFalse((self.temporary / "escape").exists())

    def test_texts_already_there_are_refused_and_left_alone(self):
        (self.prefix / "licences").mkdir(parents=True)
        with self.assertRaisesRegex(licences.Unusable, "there already"):
            self.collect()
        self.assertEqual(list((self.prefix / "licences").iterdir()), [])

    def test_the_command_collects_as_build_sh_calls_it(self):
        scripts = self.temporary / "scripts"
        scripts.mkdir()
        for name in ("licences.py", "check.py", "fetch.py"):
            shutil.copy2(ROOT / "scripts" / "tools" / name, scripts / name)
        (scripts / "sources.json").write_text(json.dumps(self.components))
        command = ["/usr/bin/python3", "-I", "-B", str(scripts / "licences.py"),
                   str(self.sources), str(self.prefix)]
        result = subprocess.run(command, capture_output=True, text=True, timeout=120)
        self.assertEqual((result.returncode, result.stderr), (0, ""), result.stdout)
        self.assertTrue((self.prefix / "licences" / "lib" / "lib-1" / "COPYING").is_file())
        again = subprocess.run(command, capture_output=True, text=True, timeout=120)
        self.assertEqual(again.returncode, 1, again.stdout + again.stderr)
        self.assertIn("ERROR: ", again.stderr)
        self.assertNotIn("Traceback", again.stderr)


class StampTests(unittest.TestCase):
    """stamp.py records, as build.sh builds a prefix, the archives it was built from
    and the files that came out; a prefix that does not match is refused."""

    FILES = {"bin/qemu-img": b"program", "lib/libslirp.0.dylib": b"library",
             "share/qemu/keymaps/en-us": b"keys"}

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos stamp test ")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name).resolve()
        self.prefix = self.temporary / "a prefix"
        for name, content in self.FILES.items():
            self.write(name, content)
        # What is pinned by content elsewhere is not the stamp's business.
        self.write("python/lib/os.py", b"# os\n")
        self.write("licences/x/x-1/COPYING", b"terms\n")
        self.components = [
            {"name": "x", "version": "1", "licence": "MIT", "files": ["bin/x"],
             "url": "https://example.invalid/x-1.tar", "sha256": "1" * 64,
             "includes": [{"name": "inner", "version": "2", "licence": "MIT",
                           "url": "https://example.invalid/inner-2.tar",
                           "sha256": "2" * 64}]}]
        self.archives = {"x-1.tar": "1" * 64, "inner-2.tar": "2" * 64}
        self.stamp = self.prefix / "BUILT-FROM.json"

    def write(self, name, content):
        path = self.prefix / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        return path

    def problems(self):
        return stamp.problems(self.prefix, self.components)

    def assert_one(self, *words):
        problems = self.problems()
        self.assertEqual(len(problems), 1, problems)
        for word in (*words, "BUILT-FROM.json", "build.sh"):
            self.assertIn(word, problems[0])

    def test_a_prefix_that_matches_its_stamp_and_the_pins_has_no_problems(self):
        stamp.write(self.prefix, self.archives)
        self.assertEqual(self.problems(), [])
        recorded = json.loads(self.stamp.read_text())
        self.assertEqual(recorded, {"archives": self.archives,
                                    "files": {name: digest(content) for name, content
                                              in self.FILES.items()}})

    def test_a_prefix_without_a_stamp_is_reported(self):
        self.assert_one("missing")

    def test_the_stamp_says_what_it_is_told_was_built_not_what_is_pinned_now(self):
        stamp.write(self.prefix, {**self.archives, "x-1.tar": "9" * 64})
        self.assert_one("x-1.tar", "9" * 64, "1" * 64)

    def test_a_pin_that_changed_since_the_build_is_reported(self):
        stamp.write(self.prefix, self.archives)
        self.components[0]["includes"][0]["sha256"] = "3" * 64
        self.assert_one("inner-2.tar")

    def test_an_archive_added_or_dropped_since_the_build_is_reported(self):
        for archives, word in (({"x-1.tar": "1" * 64}, "inner-2.tar"),
                               ({**self.archives, "old-0.tar": "0" * 64}, "old-0.tar")):
            with self.subTest(word=word):
                self.stamp.unlink(missing_ok=True)
                stamp.write(self.prefix, archives)
                self.assert_one(word)

    def test_a_built_file_changed_removed_or_added_since_the_build_is_reported(self):
        stamp.write(self.prefix, self.archives)
        for name, content in self.FILES.items():
            with self.subTest(name=name):
                path = self.write(name, b"another")
                self.assert_one(name, "not the file")
                path.unlink()
                self.assert_one(name, "not there")
                self.write(name, content)
        for name in ("bin/qemu-system-i386", "lib/extra.dylib", "share/qemu/other.rom"):
            with self.subTest(name=name):
                path = self.write(name, b"added")
                self.assert_one(name, "not one the build made")
                path.unlink()
        path = self.prefix / "bin" / "qemu-img"
        path.unlink()
        path.symlink_to(self.write("elsewhere", self.FILES["bin/qemu-img"]))
        self.assert_one("bin/qemu-img")

    def test_a_stamp_that_cannot_be_understood_is_reported(self):
        for content in ("", "not json", "[]", '{"archives": {}}',
                        '{"archives": [], "files": {}}'):
            with self.subTest(content=content):
                self.stamp.write_text(content)
                self.assert_one("cannot be read")

    def test_a_stamp_that_is_a_link_is_reported(self):
        stamp.write(self.prefix, self.archives)
        self.stamp.rename(self.temporary / "stamp")
        self.stamp.symlink_to(self.temporary / "stamp")
        self.assert_one("link")

    def test_a_stamp_is_never_written_over(self):
        stamp.write(self.prefix, self.archives)
        before = self.stamp.read_bytes()
        with self.assertRaises(FileExistsError):
            stamp.write(self.prefix, {})
        self.assertEqual(self.stamp.read_bytes(), before)

    def test_the_command_records_what_build_sh_tells_it(self):
        command = ["/usr/bin/python3", "-I", "-B",
                   str(ROOT / "scripts" / "tools" / "stamp.py"), str(self.prefix)]
        # "<name> <file> <sha256>", as build.sh holds the sources it has checked.
        told = "".join(f"- {name} {sha256}\n" for name, sha256 in self.archives.items())
        result = subprocess.run(command, input=told, capture_output=True, text=True,
                                timeout=120)
        self.assertEqual((result.returncode, result.stderr), (0, ""), result.stdout)
        self.assertEqual(self.problems(), [])
        for told in ("", "x-1.tar\n"):
            with self.subTest(told=told):
                self.stamp.unlink(missing_ok=True)
                result = subprocess.run(command, input=told, capture_output=True,
                                        text=True, timeout=120)
                self.assertEqual(result.returncode, 1)
                self.assertIn("ERROR: ", result.stderr)
                self.assertFalse(self.stamp.exists())


class NoticeTests(unittest.TestCase):
    """notices.py gathers the copyright and permission notices of the source files a
    build compiled, from what the build recorded."""

    BSD = ("Redistribution and use in source and binary forms are permitted.\n"
           " * Copyright (c) 1990 The Regents")
    GPL = ("This program is free software; you can redistribute it and/or modify\n"
           " * it under the terms of the GNU General Public License.")

    def setUp(self):
        # No spaces: dependency files hold names apart by them, and build.sh takes no
        # folder whose path has one.
        temporary = tempfile.TemporaryDirectory(prefix="webos-notice-test-")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name).resolve()
        self.work = self.temporary / "work"
        self.source = self.work / "src" / "lib"
        self.build = self.work / "build" / "lib"
        self.source.mkdir(parents=True)
        self.build.mkdir(parents=True)
        self.spec = {"notices": "collected-notices.txt", "build": "lib"}

    def put(self, path, content):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content if isinstance(content, bytes) else content.encode())
        return path

    def compiled(self, name, content, headers=(), folder=""):
        """A source file, its object and the record a compiler leaves of both."""
        source = self.put(self.source / name, content)
        build = self.build / folder
        stem = Path(name).stem
        self.put(build / f"{stem}.o", "object")
        words = " \\\n  ".join([os.path.relpath(source, build), *map(str, headers)])
        self.put(build / f"{stem}.d", f"{stem}.o: {words}\n")
        return source

    def text(self):
        return notices.text(self.work, "lib", "1.0", self.spec)

    def assert_holds(self, *words, text=None):
        text = self.text() if text is None else text
        for word in words:
            self.assertIn(word, text)

    def assert_lacks(self, *words):
        text = self.text()
        for word in words:
            self.assertNotIn(word, text)

    def test_a_permissive_notice_is_given_with_the_file_that_holds_it(self):
        self.compiled("one.c", f"/*\n * {self.BSD}\n */\nint secret_code;\n")
        self.assert_holds("lib 1.0", "one.c", "The Regents", "Redistribution and use")
        self.assert_lacks("secret_code")

    def test_the_same_notice_is_given_once_under_every_file_that_holds_it(self):
        self.compiled("b.c", f"/*\n * {self.BSD}\n */\n")
        self.compiled("a.c", f"/* {self.BSD} */\n")  # laid out differently
        text = self.text()
        self.assertEqual(text.count("The Regents"), 1, text)
        self.assertLess(text.index("a.c"), text.index("b.c"))
        self.assertLess(text.index("b.c"), text.index("The Regents"))

    def test_a_file_under_gpl_terms_only_is_left_to_its_licence_text(self):
        self.compiled("gpl.c", f"/* Copyright 2000 Gnu Author\n * {self.GPL}\n */\n")
        self.compiled("spdx.c", "// SPDX-License-Identifier: LGPL-2.1-or-later\n"
                                "// Copyright 2001 Library Author\n")
        self.compiled("short.c", "/* Copyright 2002 Short Author. GPLv2. */\n")
        self.assert_lacks("Gnu Author", "Library Author", "Short Author")

    def test_a_permissive_notice_within_a_gpl_file_is_taken(self):
        self.compiled("mixed.c", f"/* Copyright 2000 Gnu Author\n * {self.GPL}\n */\n"
                                 f"int x;\n\n/* copied from elsewhere:\n * {self.BSD}\n"
                                 " */\nint y;\n")
        self.assert_holds("The Regents", "mixed.c")

    def test_the_forms_permissive_terms_take_outweigh_a_mention_of_the_gpl(self):
        forms = (
            "Permission is hereby granted, free of charge, to any person.",
            "Redistribution and use in source and binary forms, with or without",
            "Permission to use, copy, modify, and/or distribute this software",
            "WITHIN THAT CONSTRAINT, permission to use, copy, modify, and\n * "
            "distribute this software for any purpose and without fee is hereby granted",
            "Permission is granted to anyone to use this software for any purpose",
            "Permission is granted to freely reproduce and distribute this software",
            "The author disclaims copyright to this source code.",
            "This code is in the public domain.",
            "SPDX-License-Identifier: MIT",
            "SPDX-License-Identifier: (GPL-2.0-only OR BSD-3-Clause)",
            "SPDX-License-Identifier: Apache-2.0",
            "Licensed under a BSD-style license.",
            "This file is released under the MIT license.",
            "It may be used under the zlib license.",
            "The original code is dual-licensed Apache-2.0 or LGPLv2.1+",
            "SPDX-License-Identifier: LGPL-2.1-or-later OR AFL-2.0",
            "It is modelled on the public-domain XZ Embedded code.",
        )
        for index, form in enumerate(forms):
            self.compiled(f"form{index}.c", f"/* Copyright 2000 Holder{index}x\n"
                                            f" * {form}\n * Or the GNU General Public "
                                            "License.\n */\n")
        text = self.text()
        for index, form in enumerate(forms):
            self.assertIn(f"Holder{index}x", text, form)

    def test_a_copyright_that_states_no_terms_is_taken(self):
        self.compiled("bare.c", "/* Copyright (C) 2003 Bare Holder */\n")
        self.compiled("sign.c", "// \N{COPYRIGHT SIGN} 2004 Sign Holder\n")
        self.assert_holds("Bare Holder", "Sign Holder")

    def test_a_holder_named_apart_from_the_terms_is_taken(self):
        self.compiled("apart.c", "/* SPDX-License-Identifier: MIT */\n\n"
                                 "/*\n * Copyright (c) 2011 Apart Holder\n */\n")
        self.assert_holds("Apart Holder", "SPDX-License-Identifier: MIT")

    def test_comments_of_every_form_are_read(self):
        self.compiled("lines.c", "// Copyright 2001 Line Holder\n"
                                 "// Permission is hereby granted\n"
                                 "// to anyone.\nint x; /* Copyright 2002 Trailing */\n")
        self.compiled("hash.S", "#\n# Copyright 2003 Hash Holder\n#\n"
                                "#include <x.h>\n.text\n")
        self.compiled("open.c", "int x;\n/* Copyright 2004 Unclosed Holder\n")
        self.assert_holds("Line Holder", "to anyone.", "Trailing", "Hash Holder",
                          "Unclosed Holder")
        self.assert_lacks("#include")

    def test_what_a_string_holds_is_not_taken_for_a_comment(self):
        self.compiled("strings.c", 'char *a = "/* Copyright 2000 In A String */";\n'
                                   "char b = '\"';\n"
                                   "/* Copyright 2001 After The Strings */\n"
                                   "#error don't\n"
                                   "/* Copyright 2002 After The Apostrophe */\n")
        self.assert_holds("After The Strings", "After The Apostrophe")
        self.assert_lacks("In A String")

    def test_comments_without_a_notice_are_not_taken(self):
        self.compiled("plain.c", "/* Copyright 2000 A Holder */\n\n"
                                 "/* adds the numbers */\n")
        self.assert_holds("A Holder")
        self.assert_lacks("adds the numbers")

    def test_headers_and_generated_files_the_build_read_are_taken(self):
        header = self.put(self.source / "include" / "inline.h",
                          "/* Copyright 2000 Header Holder */\n")
        generated = self.put(self.build / "gen" / "table.h",
                             "/* Copyright 2001 Generated Holder */\n")
        self.compiled("one.c", "int x;\n", headers=[header, "gen/table.h"])
        self.assert_holds("Header Holder", "include/inline.h", "Generated Holder",
                          "build/gen/table.h")

    def test_only_files_of_this_component_s_build_are_taken(self):
        system = self.put(self.temporary / "sdk" / "stdio.h",
                          "/* Copyright 2000 System Holder */\n")
        other = self.put(self.work / "src" / "other" / "o.h",
                         "/* Copyright 2001 Other Holder */\n")
        self.put(self.source / "unused.c", "/* Copyright 2002 Unused Holder */\n")
        self.compiled("one.c", "/* Copyright 2003 Used Holder */\n",
                      headers=[system, other])
        self.assert_holds("Used Holder")
        self.assert_lacks("System Holder", "Other Holder", "Unused Holder")

    def test_records_in_the_forms_automake_leaves_are_read(self):
        self.put(self.source / "deep" / "er.c", "/* Copyright 2000 Deep Holder */\n")
        self.put(self.source / "deep" / "er.h", "/* Copyright 2001 Deep Header */\n")
        # Objects in a subfolder, compiled from the folder above it; libtool's
        # object beside the record's own; and the empty rules that -MP adds.
        self.put(self.build / "sub" / "deep" / "er.lo", "libtool's")
        self.put(self.build / "sub" / "deep" / ".libs" / "er.o", "object")
        self.put(self.build / "sub" / "deep" / ".deps" / "er.Plo",
                 "deep/er.lo: ../../../src/lib/deep/er.c \\\n"
                 " ../../../src/lib/deep/er.h\n"
                 "../../../src/lib/deep/er.h:\n")
        self.put(self.build / ".deps" / "none.Po", "# dummy\n")
        self.assert_holds("Deep Holder", "Deep Header")

    def test_a_record_left_under_the_name_of_a_program_covers_the_object(self):
        # One make rule compiles a library's object, another the same source into
        # a test program in one step; the second writes over the first's record.
        source = self.put(self.source / "uuid_time.c",
                          "/* Copyright 2000 Time Holder */\n")
        self.put(self.build / "uuid_time.o", "object")
        self.put(self.build / "uuid_time.d",
                 f"uuid_time: {os.path.relpath(source, self.build)}\n")
        self.assert_holds("Time Holder")

    def test_a_libtool_object_is_covered_by_the_record_of_its_object_file(self):
        # With dependency tracking off in automake, only -MD's record is left, in
        # .libs, and the .deps file is empty.
        source = self.put(self.source / "x.c", "/* Copyright 2000 Lo Holder */\n")
        self.put(self.build / "x.lo", "libtool's")
        self.put(self.build / ".deps" / "x.Plo", "")
        self.put(self.build / ".libs" / "x.o", "object")
        self.put(self.build / ".libs" / "x.d",
                 f".libs/x.o: {os.path.relpath(source, self.build)}\n")
        self.assert_holds("Lo Holder")

    def test_what_configure_left_of_its_trial_compiles_is_not_a_build(self):
        self.compiled("one.c", "/* Copyright 2000 Real Holder */\n")
        self.put(self.build / "libconftest.d", "libconftest.dylib: conftest.c\n")
        self.put(self.build / "sub" / "conftest.d", "conftest.o: conftest.c\n")
        self.assert_holds("Real Holder")

    def test_an_object_without_a_record_stops(self):
        self.compiled("one.c", "int x;\n")
        for name in ("stray.o", "sub/.libs/stray.o", "stray.lo"):
            with self.subTest(name=name):
                stray = self.put(self.build / name, "object")
                with self.assertRaisesRegex(notices.Unusable, "stray.*no record"):
                    self.text()
                stray.unlink()

    def test_a_build_that_recorded_nothing_stops(self):
        with self.assertRaisesRegex(notices.Unusable, "no record"):
            self.text()

    def test_a_recorded_file_that_cannot_be_found_stops(self):
        self.compiled("one.c", "int x;\n", headers=["../gone/away.h"])
        with self.assertRaisesRegex(notices.Unusable, "away.h"):
            self.text()

    def test_ninja_s_records_are_asked_of_ninja(self):
        self.put(self.source / "a.c", "/* Copyright 2000 Ninja Holder */\n")
        self.put(self.build / "t.p" / "a.c.o", "object")
        self.put(self.build / ".ninja_deps", "binary")
        shims = self.temporary / "shims"
        ninja = self.put(shims / "ninja", "#!/bin/sh\n"
                         '[ "$1 $3 $4" = "-C -t deps" ] || exit 1\n'
                         "printf 't.p/a.c.o: #deps 1, deps mtime 5 (VALID)\\n"
                         "    ../../src/lib/a.c\\n\\n'\n")
        ninja.chmod(0o755)
        with mock.patch.dict(os.environ, PATH=f"{shims}:{os.environ['PATH']}"):
            self.assert_holds("Ninja Holder", "a.c")
            self.put(self.build / "t.p" / "b.c.o", "object")
            with self.assertRaisesRegex(notices.Unusable, "b.c.o.*no record"):
                self.text()

    def test_the_text_is_the_same_wherever_and_in_whatever_order_it_was_built(self):
        def build(work, order):
            self.work, self.source = work, work / "src" / "lib"
            self.build = work / "build" / "lib"
            generated = self.put(self.build / "made.h", "/* Copyright 2000 Generator,\n"
                                 f" * from {work}/src/lib/in.txt */\n")
            for name in order:
                self.compiled(name, f"/* Copyright 2001 Holder of {name} */\n",
                              headers=[generated])
            return self.text()

        first = build(self.temporary / "first", ("a.c", "b.c", "c.c"))
        second = build(self.temporary / "second-folder", ("c.c", "a.c", "b.c"))
        self.assertEqual(first, second)
        self.assertNotIn(str(self.temporary), first)

    def test_a_notice_that_is_not_utf_8_keeps_its_letters(self):
        self.compiled("latin.c", "/* Copyright 1997 Tekniska H\xf6gskolan */\n"
                      .encode("latin-1"))
        self.compiled("utf.c", "/* Copyright 1998 J\u00f6rg */\n")
        self.assert_holds("H\u00f6gskolan", "J\u00f6rg")

    def test_source_folders_of_prebuilt_firmware_are_read_with_the_exceptions(self):
        qemu = self.work / "src" / "qemu"
        for name, holder in (("rom/a.c", "A"), ("rom/net/other.c", "Other"),
                             ("rom/net/mine.c", "Mine"), ("rom/b.S", "B"),
                             ("rom/script.py", "Script"), ("single.S", "Single"),
                             ("rom/net/kept/k.c", "Kept"), ("elsewhere/c.c", "Elsewhere")):
            comment = (f"# Copyright 2000 Holder{holder}x\n" if name.endswith(".py")
                       else f"/* Copyright 2000 Holder{holder}x */\n")
            self.put(qemu / name, comment)
        self.spec = {"notices": "collected-notices.txt",
                     "folders": ["rom", "single.S", "rom/net/mine.c", "rom/net/kept"],
                     "except": ["rom/net"]}
        text = self.text()
        for holder in ("A", "Mine", "B", "Single", "Kept"):
            self.assertIn(f"Holder{holder}x", text)
        for holder in ("Other", "Script", "Elsewhere"):
            self.assertNotIn(f"Holder{holder}x", text)
        self.assertIn("rom/net/mine.c", text)

    def test_a_firmware_folder_that_is_not_there_stops(self):
        self.put(self.work / "src" / "qemu" / "rom" / "a.c", "int x;\n")
        self.spec = {"notices": "n.txt", "folders": ["rom", "gone"]}
        with self.assertRaisesRegex(notices.Unusable, "gone"):
            self.text()

    def components(self, **sums):
        return [{"name": name, "version": "1", "licence": "MIT", "files": [f"bin/{name}"],
                 "url": f"https://example.invalid/{name}.tar", "sha256": "1" * 64,
                 "licence_files": [
                     {"member": f"{name}-1/COPYING", "sha256": "2" * 64},
                     {"notices": "collected-notices.txt", "build": name,
                      "sha256": sha256}]} for name, sha256 in sums.items()]

    def two_builds(self):
        for name in ("lib", "more"):
            self.source = self.work / "src" / name
            self.build = self.work / "build" / name
            self.compiled("one.c", f"/* Copyright 2000 {name} holder */\n")
        return {name: notices.text(self.work, name, "1",
                                   {"notices": "n", "build": name})
                for name in ("lib", "more")}

    def test_each_text_is_written_beside_its_component_s_licences(self):
        texts = self.two_builds()
        prefix = self.temporary / "prefix"
        (prefix / "licences" / "lib").mkdir(parents=True)
        notices.write(self.work, prefix, self.components(
            **{name: digest(text.encode()) for name, text in texts.items()}))
        for name, text in texts.items():
            path = prefix / "licences" / name / "collected-notices.txt"
            self.assertEqual(path.read_text(encoding="utf-8"), text)
            self.assertEqual(path.stat().st_mode & 0o777, 0o644)

    def test_texts_other_than_the_listed_ones_stop_and_every_sum_is_told(self):
        texts = self.two_builds()
        prefix = self.temporary / "prefix"
        with self.assertRaises(notices.Unusable) as raised:
            notices.write(self.work, prefix,
                          self.components(lib="0" * 64, more="0" * 64))
        for name, text in texts.items():
            self.assertIn(f"{name}: ", str(raised.exception))
            self.assertIn(digest(text.encode()), str(raised.exception))
            # Left for whoever has to compare it with the last one.
            self.assertTrue(
                (prefix / "licences" / name / "collected-notices.txt").is_file())

    def test_a_text_that_is_there_already_is_not_written_over(self):
        texts = self.two_builds()
        prefix = self.temporary / "prefix"
        kept = self.put(prefix / "licences" / "lib" / "collected-notices.txt", "mine")
        with self.assertRaises(FileExistsError):
            notices.write(self.work, prefix, self.components(
                **{name: digest(text.encode()) for name, text in texts.items()}))
        self.assertEqual(kept.read_text(), "mine")

    def test_the_command_writes_the_texts_as_build_sh_calls_it(self):
        texts = self.two_builds()
        scripts = self.temporary / "scripts"
        scripts.mkdir()
        for name in ("notices.py", "licences.py", "check.py", "fetch.py"):
            shutil.copy2(ROOT / "scripts" / "tools" / name, scripts / name)
        (scripts / "sources.json").write_text(json.dumps(self.components(
            **{name: digest(text.encode()) for name, text in texts.items()})))
        prefix = self.temporary / "prefix"
        command = ["/usr/bin/python3", "-I", "-B", str(scripts / "notices.py"),
                   str(self.work), str(prefix)]
        result = subprocess.run(command, capture_output=True, text=True, timeout=120)
        self.assertEqual((result.returncode, result.stderr), (0, ""), result.stdout)
        again = subprocess.run(command, capture_output=True, text=True, timeout=120)
        self.assertEqual(again.returncode, 1, again.stdout + again.stderr)
        self.assertIn("ERROR: ", again.stderr)
        self.assertNotIn("Traceback", again.stderr)


class AppLicenceTests(ToolsFixture, unittest.TestCase):
    """An app that carries tools must carry their licence material: the list of
    files, each component's texts and notices that name it."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos app licence test ")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name).resolve()
        self.components = fetch.load(SOURCES)
        self.app = self.temporary / "Test.app"
        self.resources = self.app / "Contents" / "Resources"
        self.tools = self.resources / "Tools"
        self.licences = self.resources / "Licences"
        listing = {}
        for name in shipped_files():
            path = self.tools / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(f"stand-in for {name}\n")
            listing[name] = licences.listing_entry(name, self.components)
        (self.tools / "COMPONENTS.json").write_text(json.dumps(listing))
        self.prefix = self.temporary / "prefix"
        self.build_licences()
        shutil.copytree(self.prefix / "licences", self.licences)
        self.notices = self.resources / "THIRD_PARTY_NOTICES.md"
        self.notices.write_text(notices_table(self.components))

    def problems(self):
        return licences.app_problems(self.app, self.components)

    def assert_one(self, *words):
        problems = self.problems()
        self.assertEqual(len(problems), 1, problems)
        for word in words:
            self.assertIn(word, problems[0])

    def a_text(self, name):
        return next(p for p in sorted((self.licences / name).rglob("*")) if p.is_file())

    def test_a_complete_app_has_no_problems(self):
        self.assertEqual(self.problems(), [])

    def test_an_app_without_tools_needs_none_of_it(self):
        shutil.rmtree(self.tools)
        shutil.rmtree(self.licences)
        self.notices.write_text("nothing")
        self.assertEqual(self.problems(), [])

    def test_a_tools_entry_that_is_no_folder_is_reported(self):
        shutil.rmtree(self.tools)
        self.tools.write_text("")
        self.assertTrue(any("not a folder" in p for p in self.problems()))

    def test_each_missing_licence_text_is_reported(self):
        for name in VERSIONS_AND_LICENCES:
            with self.subTest(name=name):
                path = self.a_text(name)
                content = path.read_bytes()
                path.unlink()
                self.assert_one(name, "missing")
                path.write_bytes(content)

    def test_a_missing_licences_folder_is_reported(self):
        shutil.rmtree(self.licences)
        self.assertTrue(any("Licences" in p for p in self.problems()), self.problems())

    def test_a_changed_licence_text_is_reported(self):
        self.a_text("openssl").write_text("something else")
        self.assert_one("openssl", "not the listed text")

    def test_a_component_with_no_text_listed_is_reported(self):
        for entry in self.components:
            if entry["name"] == "pixman":
                del entry["licence_files"]
        shutil.rmtree(self.licences / "pixman")
        self.assert_one("pixman", "names no licence text")

    def test_a_tool_file_that_is_not_listed_is_reported(self):
        (self.tools / "lib" / "libgio-2.0.0.dylib").write_text("added")
        self.assert_one("lib/libgio-2.0.0.dylib", "not listed")

    def test_a_listed_file_with_no_component_is_reported(self):
        extra = self.tools / "bin" / "surprise"
        extra.write_text("added")
        listing = json.loads((self.tools / "COMPONENTS.json").read_text())
        listing["bin/surprise"] = listing["bin/qemu-img"]
        (self.tools / "COMPONENTS.json").write_text(json.dumps(listing))
        self.assert_one("bin/surprise", "no component")

    def test_a_listed_file_that_is_not_there_is_reported(self):
        (self.tools / "bin" / "e2fsck").unlink()
        self.assert_one("bin/e2fsck", "not there")

    def test_a_listing_that_says_something_else_is_reported(self):
        listing = json.loads((self.tools / "COMPONENTS.json").read_text())
        listing["share/qemu/bios-256k.bin"] = listing["bin/qemu-img"]
        (self.tools / "COMPONENTS.json").write_text(json.dumps(listing))
        self.assert_one("share/qemu/bios-256k.bin", "seabios")

    def test_a_missing_or_unreadable_list_of_components_is_reported(self):
        path = self.tools / "COMPONENTS.json"
        for content in (None, "not json", "[]"):
            with self.subTest(content=content):
                if content is None:
                    path.unlink()
                else:
                    path.write_text(content)
                self.assert_one("COMPONENTS.json")

    def test_a_link_among_the_tools_is_reported(self):
        path = self.tools / "bin" / "e2fsck"
        path.unlink()
        path.symlink_to("debugfs")
        self.assertTrue(any("bin/e2fsck" in p and "link" in p for p in self.problems()),
                        self.problems())

    def test_a_list_of_components_that_is_a_link_is_reported(self):
        path = self.tools / "COMPONENTS.json"
        elsewhere = self.temporary / "COMPONENTS.json"
        path.rename(elsewhere)
        path.symlink_to(elsewhere)
        self.assert_one("COMPONENTS.json", "link")

    def test_notices_must_name_each_component_version_and_licence(self):
        complete = self.notices.read_text()
        for name, (version, licence) in VERSIONS_AND_LICENCES.items():
            row = f"| {name} | {version} | {licence} |"
            self.assertIn(row, complete)
            for other in ("", f"{name} {version} {licence}",
                          f"| {name} | 0.0 | {licence} |", f"| {name} | {version} | X |"):
                with self.subTest(name=name, other=other):
                    self.notices.write_text(complete.replace(row, other))
                    self.assert_one(name, version)

    def test_missing_notices_are_reported(self):
        self.notices.unlink()
        self.assertTrue(any("THIRD_PARTY_NOTICES.md" in p for p in self.problems()))

    def test_the_repository_s_notices_name_every_component(self):
        components = fetch.load(SOURCES)
        for name in ("THIRD_PARTY_NOTICES.md", "release/public/THIRD_PARTY_NOTICES.md"):
            path = ROOT / name
            if path.is_file():  # the published repository has only the first
                self.assertEqual(licences.notice_problems(path.read_text(), components),
                                 [], name)
                # What the application holds beyond the licence files is said so,
                # and the notices no longer leave the files' own notices to the sources.
                self.assertIn("collected-notices.txt", path.read_text(), name)
                self.assertNotIn("are in those archives", path.read_text(), name)

    def distribution_checks(self):
        """tests/distribution.py's answers, run from a copy that is pinned to the
        stand-ins."""
        root = self.temporary / "repository"
        if not root.exists():
            shutil.copytree(ROOT / "scripts" / "tools", root / "scripts" / "tools",
                            ignore=shutil.ignore_patterns("__pycache__"))
            (root / "tests").mkdir()
            shutil.copy2(ROOT / "tests" / "distribution.py", root / "tests")
        (root / "scripts" / "tools" / "sources.json").write_text(
            json.dumps(self.components))
        executable = self.app / "Contents" / "MacOS" / "WebOSEmulator"
        executable.parent.mkdir(parents=True, exist_ok=True)
        executable.write_text("not a program")
        (self.app / "Contents" / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "io.github.heartu2.webosonmac",
            "CFBundleShortVersionString": "0.2.0",
            "CFBundleExecutable": "WebOSEmulator"}))
        result = subprocess.run(
            [sys.executable, "-B", str(root / "tests" / "distribution.py"), str(self.app)],
            capture_output=True, text=True, timeout=120)
        report = json.loads(result.stdout)
        return {c["name"]: c["pass"] for c in report["checks"]}, report, result.returncode

    def test_the_distribution_check_applies_them(self):
        name = "bundled tools come with their licence material"
        checks, report, _ = self.distribution_checks()
        self.assertTrue(checks[name], report)
        self.a_text("seavgabios").unlink()
        checks, report, status = self.distribution_checks()
        self.assertFalse(checks[name])
        self.assertEqual(status, 1)
        self.assertTrue(any("seavgabios" in p for p in report["licence_problems"]))

    def test_the_artifact_audit_applies_them(self):
        executable = self.app / "Contents" / "MacOS" / "WebOSEmulator"
        executable.parent.mkdir(parents=True)
        executable.write_text("not a program")
        (self.app / "Contents" / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "io.github.heartu2.webosonmac",
            "CFBundleShortVersionString": "0.2.0",
            "CFBundleExecutable": "WebOSEmulator"}))
        inspect = runpy.run_path(str(ROOT / "scripts" / "audit-artifact.py"))["inspect"]
        inspect.__globals__["COMPONENTS"] = self.components
        def found():
            return [p for p in inspect(self.app)["problems"]
                    if p.startswith("licence material: ")]

        self.assertEqual(found(), [])
        self.a_text("ipxe-pcnet").unlink()
        self.assertEqual(len(found()), 1, found())
        self.assertIn("ipxe-pcnet", found()[0])

    def test_the_artifact_audit_uses_sources_json(self):
        namespace = runpy.run_path(str(ROOT / "scripts" / "audit-artifact.py"))
        self.assertEqual(namespace["COMPONENTS"], fetch.load(SOURCES))

    def test_the_artifact_audit_wants_this_release_number(self):
        executable = self.app / "Contents" / "MacOS" / "WebOSEmulator"
        executable.parent.mkdir(parents=True)
        executable.write_text("not a program")
        inspect = runpy.run_path(str(ROOT / "scripts" / "audit-artifact.py"))["inspect"]
        inspect.__globals__["COMPONENTS"] = self.components
        for version, wanted in (("0.1.0", True), ("0.2.0", False), ("0.2.1", True)):
            (self.app / "Contents" / "Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": "io.github.heartu2.webosonmac",
                "CFBundleShortVersionString": version,
                "CFBundleExecutable": "WebOSEmulator"}))
            found = [p for p in inspect(self.app)["problems"] if "candidate version" in p]
            self.assertEqual(bool(found), wanted, (version, found))


@unittest.skipUnless(shutil.which("clang"), "needs clang")
class ImageGuardTests(unittest.TestCase):
    """scripts/make-dmg.sh makes no image of an app that carries tools without
    their licence material. A copy of it runs with a stand-in for build-app.sh, and
    with a hdiutil that only notes that it was asked."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos image test ")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name).resolve()
        self.repository = self.temporary / "repository"
        shutil.copytree(ROOT / "scripts" / "tools", self.repository / "scripts" / "tools",
                        ignore=shutil.ignore_patterns("__pycache__"))
        for name in ("make-dmg.sh", "make-dmg-background.swift", "audit-artifact.py", "read-me-first.txt"):
            shutil.copy2(ROOT / "scripts" / name, self.repository / "scripts" / name)
        for name in ("LICENSE", "THIRD_PARTY_NOTICES.md"):
            shutil.copy2(ROOT / name, self.repository / name)
        self.asked = self.temporary / "hdiutil.log"
        shims = self.temporary / "shims"
        shims.mkdir()
        self.script(shims / "hdiutil", f'echo "$@" >> "{self.asked}"; exit 1')
        self.environment = dict(os.environ, PATH=f"{shims}:{os.environ['PATH']}",
                                TMPDIR=str(self.temporary))

    def script(self, path, body):
        path.write_text(f"#!/bin/bash\nset -e\n{body}\n")
        path.chmod(0o755)

    def make_image(self, tools):
        """Runs make-dmg.sh on a small signed app, with or without a Tools folder."""
        source = self.temporary / "app.c"
        source.write_text("int main(void) { return 0; }\n")
        program = self.temporary / "program"
        subprocess.run(["clang", "-arch", "arm64", str(source), "-o", str(program)],
                       check=True, capture_output=True)
        extra = 'mkdir -p "$APP/Contents/Resources/Tools/bin"' if tools else ""
        self.script(self.repository / "scripts" / "build-app.sh", f'''
APP="$(cd "$(dirname "$0")/.." && pwd)/app/build/WebOS Emulator.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "{program}" "$APP/Contents/MacOS/WebOSEmulator"
cat > "$APP/Contents/Info.plist" <<'END'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>WebOSEmulator</string>
<key>CFBundleIdentifier</key><string>io.github.heartu2.webosonmac</string>
<key>CFBundleShortVersionString</key><string>0.2.0</string>
</dict></plist>
END
: > "$APP/Contents/Resources/ClassicWebOS.icns"
{extra}
codesign --force --sign - "$APP"''')
        return subprocess.run(
            [str(self.repository / "scripts" / "make-dmg.sh")], capture_output=True,
            text=True, timeout=120, env=self.environment, cwd=self.temporary)

    def test_an_app_with_tools_and_no_licence_material_makes_no_image(self):
        result = self.make_image(tools=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("COMPONENTS.json", result.stdout + result.stderr)
        self.assertFalse(self.asked.exists(), "an image was begun")

    def test_an_app_without_tools_gets_as_far_as_the_image(self):
        result = self.make_image(tools=False)
        self.assertNotIn("COMPONENTS.json", result.stdout + result.stderr)
        self.assertIn("create", self.asked.read_text(), result.stderr)


@unittest.skipUnless(TOOL_SOURCES, "WEBOS_TOOL_SOURCES is not set")
class RealLicenceTests(unittest.TestCase):
    """The real archives in WEBOS_TOOL_SOURCES hold what sources.json names."""

    @classmethod
    def setUpClass(cls):
        cls.temporary = tempfile.TemporaryDirectory(prefix="webos real licences ")
        cls.components = fetch.load(SOURCES)
        cls.folder = Path(cls.temporary.name).resolve() / "licences"
        licences.collect(Path(TOOL_SOURCES), cls.folder.parent, cls.components)

    @classmethod
    def tearDownClass(cls):
        cls.temporary.cleanup()

    def test_every_archive_is_there_as_pinned(self):
        for name, record in fetch.archives(self.components):
            path = Path(TOOL_SOURCES) / fetch.saved_name(record)
            with open(path, "rb") as file:
                found = hashlib.sha256()
                while block := file.read(1 << 20):
                    found.update(block)
            self.assertEqual(found.hexdigest(), record["sha256"], name)

    def test_the_texts_are_the_listed_ones_and_say_what_the_licence_says(self):
        # All but the collected notices, which only a build can give.
        self.assertEqual(
            licences.text_problems(self.folder, self.components),
            sorted(f"licences/{name}/{spec['notices']}: the licence text is missing"
                   for name, spec in listed_texts(self.components) if "notices" in spec))
        for name, words in {
                "qemu": b"GNU GENERAL PUBLIC LICENSE",
                "seabios": b"GNU LESSER GENERAL PUBLIC LICENSE",
                "seavgabios": b"GNU LESSER GENERAL PUBLIC LICENSE",
                "ipxe-e1000": b"UNMODIFIED BINARY DISTRIBUTION LICENCE",
                "ipxe-pcnet": b"GNU GENERAL PUBLIC LICENSE",
                "kvmvapic": b"version 2, or (at your",
                "e2fsprogs": b"GNU LIBRARY GENERAL PUBLIC LICENSE",
                "glib": b"GNU LESSER GENERAL PUBLIC LICENSE",
                "gettext": b"GNU LESSER GENERAL PUBLIC LICENSE",
                "pcre2": b"BSD-3-Clause WITH PCRE2-exception",
                "pixman": b"Permission is hereby granted",
                "libslirp": b"Redistribution and use in source and binary forms",
                "python": b"PYTHON SOFTWARE FOUNDATION LICENSE",
                "openssl": b"Apache License",
                "sqlite": b"disclaims copyright",
                "libffi": b"Permission is hereby granted",
                "xz": b"Permission to use, copy, modify",
                "bzip2": b"Julian",
                "expat": b"Permission is hereby granted",
                "mpdecimal": b"Redistribution and use in source and binary forms",
                "libuuid": b"Redistribution and use in source and binary forms"}.items():
            texts = b"".join(p.read_bytes() for p in (self.folder / name).rglob("*")
                             if p.is_file())
            self.assertIn(words, texts, name)

    def test_the_notice_that_e2fsck_must_carry_is_collected(self):
        record = next(c for c in self.components if c["name"] == "e2fsprogs")
        member = "e2fsprogs-1.47.4/lib/support/profile.c"
        with tarfile.open(Path(TOOL_SOURCES) / fetch.saved_name(record)) as archive:
            content = archive.extractfile(member).read()
        work = self.folder.parent / "work"
        source = work / "src" / "e2fsprogs" / "lib" / "support" / "profile.c"
        build = work / "build" / "e2fsprogs" / "lib" / "support"
        source.parent.mkdir(parents=True)
        build.mkdir(parents=True)
        source.write_bytes(content)
        (build / "profile.o").write_bytes(b"object")
        (build / "profile.d").write_text(
            f"profile.o: {os.path.relpath(source, build)}\n")
        text = notices.text(work, "e2fsprogs", "1.47.4",
                            {"notices": "n", "build": "e2fsprogs"})
        for words in ("lib/support/profile.c",
                      "Copyright (C) 1985-2005 by the Massachusetts Institute",
                      "this permission notice appear in supporting documentation"):
            self.assertIn(words, text)

    def test_no_text_names_a_home_folder(self):
        self.assertEqual(check.private_problems(self.folder, names=[], homes=[]), [])


@unittest.skipUnless(all(map(shutil.which, ("meson", "ninja", "pkg-config", "xcrun"))),
                     "needs the build tools")
class BuildGuardTests(unittest.TestCase):
    """What scripts/tools/build.sh turns down before it makes anything. A copy of
    it in a made-up repository runs with source folders that hold no real source."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos-build-test-")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name).resolve()
        self.repository = self.temporary / "repository"
        tools = self.repository / "scripts" / "tools"
        tools.mkdir(parents=True)
        for name in ("build.sh", "check.py", "fetch.py", "licences.py", "notices.py",
                     "stamp.py", "sources.json"):
            shutil.copy2(ROOT / "scripts" / "tools" / name, tools / name)
        self.script = tools / "build.sh"
        self.sources = self.temporary / "sources"
        self.sources.mkdir()
        self.work = self.temporary / "work"
        self.prefix = self.temporary / "prefix"

    def everything(self):
        return sorted(str(path) for path in self.temporary.rglob("*"))

    def assert_stops(self, message, work=None, prefix=None):
        before = self.everything()
        result = subprocess.run(
            [str(self.script), str(self.sources), str(work or self.work),
             str(prefix or self.prefix)],
            capture_output=True, text=True, timeout=60, cwd=self.temporary)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(message, result.stderr)
        self.assertEqual(self.everything(), before)

    def test_a_folder_in_the_repository_is_refused(self):
        link = self.temporary / "link"
        link.symlink_to(self.repository)
        for inner in (self.repository / "work", link / "work",
                      self.temporary / "REPOSITORY" / "work"):
            with self.subTest(inner=inner):
                self.assert_stops("in the repository", work=inner)
                self.assert_stops("in the repository", prefix=inner)

    def test_a_path_the_build_systems_cannot_take_is_refused(self):
        self.assert_stops("cannot take this path", prefix=self.temporary / "my tools")

    def test_a_prefix_with_something_in_it_is_refused(self):
        self.prefix.mkdir()
        (self.prefix / "kept").write_text("kept")
        self.assert_stops("prefix is not empty")

    def test_a_work_folder_from_an_earlier_build_is_refused(self):
        (self.work / "src").mkdir(parents=True)
        self.assert_stops("choose a new work folder")

    def test_a_missing_or_changed_source_stops_the_build(self):
        self.assert_stops("missing source")
        for component in fetch.load(SOURCES):
            (self.sources / fetch.file_name(component["url"])).write_bytes(b"changed")
        self.assert_stops("is not the pinned source")

    def test_a_changed_python_archive_stops_the_build(self):
        # Every other source is "right": a copy of sources.json pins its content.
        components = fetch.load(SOURCES)
        for component in components:
            component["sha256"] = digest(b"right")
            name = fetch.file_name(component["url"])
            content = b"changed" if component["name"] == "python" else b"right"
            (self.sources / name).write_bytes(content)
        (self.script.parent / "sources.json").write_text(json.dumps(components))
        self.assert_stops(f"{fetch.file_name(python_pin()['url'])} is not the pinned source")

    def test_a_missing_source_of_a_built_in_library_stops_the_build(self):
        # Everything the build compiles or unpacks is "right"; the sources that only
        # the licence texts come from are asked for before anything is built.
        components = fetch.load(SOURCES)
        for component in components:
            for record in (component, *component.get("source", []),
                           *component.get("includes", [])):
                record["sha256"] = digest(b"right")
        (self.script.parent / "sources.json").write_text(json.dumps(components))
        for _, record in fetch.archives(components):
            (self.sources / fetch.saved_name(record)).write_bytes(b"right")
        (self.sources / "openssl-3.5.9.tar.gz").unlink()
        self.assert_stops("missing source")
        (self.sources / "openssl-3.5.9.tar.gz").write_bytes(b"changed")
        self.assert_stops("openssl-3.5.9.tar.gz is not the pinned source")


# What a made-up archive holds, by whether an app should carry it. The names are
# the pinned archive's.
LIBRARY = "python/lib/python3.12/"
KEPT = {
    LIBRARY + "LICENSE.txt": b"licence\n",
    LIBRARY + "os.py": b"# os\n",
    LIBRARY + "cgi.py": b"#!/usr/bin/env python\n",
    LIBRARY + "turtle_like.py": b"# not turtle\n",
    LIBRARY + "unittest/__init__.py": b"",
    LIBRARY + "testing_helpers/__init__.py": b"# only a name like test\n",
    LIBRARY + "json/__init__.py": b"# json\n",
    LIBRARY + "lib-dynload/_dbm.cpython-312-darwin.so": b"module",
    LIBRARY + "site-packages/README.txt": b"readme\n",
}
LEFT_OUT = (
    "python/bin/pip3", "python/bin/idle3.12", "python/bin/python3.12-config",
    "python/include/python3.12/Python.h", "python/share/man/man1/python3.12.1",
    "python/lib/libpython3.12.dylib", "python/lib/libtcl9.0.dylib",
    "python/lib/libtcl9tk9.0.dylib", "python/lib/tcl9.0/init.tcl",
    "python/lib/tk9.0/images/logo.eps", "python/lib/itcl4.3.8/libitcl4.3.8.dylib",
    "python/lib/pkgconfig/python3.pc",
    LIBRARY + "test/test_os.py", LIBRARY + "idlelib/idle.py",
    LIBRARY + "tkinter/__init__.py", LIBRARY + "turtledemo/clock.py",
    LIBRARY + "turtle.py", LIBRARY + "ensurepip/_bundled/pip.whl",
    LIBRARY + "__pycache__/os.cpython-312.pyc",
    LIBRARY + "encodings/__pycache__/utf_8.cpython-312.pyc",
    LIBRARY + "config-3.12-darwin/python.o",
    LIBRARY + "lib-dynload/_tkinter.cpython-312-darwin.so",
    LIBRARY + "site-packages/pip/__init__.py",
    LIBRARY + "site-packages/pip-26.3.dist-info/METADATA",
)


class UnpackTests(unittest.TestCase):
    """python_runtime.py takes from the pinned Python archive what an app carries."""

    INTERPRETER = "python/bin/python3.12"

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos runtime test ")
        self.addCleanup(temporary.cleanup)
        self.temporary = Path(temporary.name).resolve()
        self.archive = self.temporary / "python.tar.gz"
        self.prefix = self.temporary / "a prefix"
        self.prefix.mkdir()
        self.members = {self.INTERPRETER: (b"interpreter", 0o755),
                        **{name: (content, 0o644) for name, content in KEPT.items()},
                        **{name: (b"left out", 0o755) for name in LEFT_OUT}}
        self.members[LIBRARY + "cgi.py"] = (KEPT[LIBRARY + "cgi.py"], 0o775)
        self.links = {"python/bin/python3": "python3.12", "python/bin/python": "python3.12"}

    def component(self, **fields):
        with tarfile.open(self.archive, "w:gz") as archive:
            folder = tarfile.TarInfo("python/lib")
            folder.type = tarfile.DIRTYPE
            archive.addfile(folder)
            for name, (content, mode) in self.members.items():
                member = tarfile.TarInfo(name)
                member.size, member.mode = len(content), mode
                archive.addfile(member, io.BytesIO(content))
            for name, target in self.links.items():
                member = tarfile.TarInfo(name)
                member.type, member.linkname = tarfile.SYMTYPE, target
                archive.addfile(member)
        return {"name": "python", "version": "3.12.16+1",
                "sha256": digest(self.archive.read_bytes()),
                "unpacked": pinned_tree({"python/bin/python3": b"interpreter", **KEPT}),
                **fields}

    def unpack(self, component=None):
        python_runtime.unpack(self.archive, self.prefix, component or self.component())

    def written(self):
        return {path.relative_to(self.prefix).as_posix(): path.read_bytes()
                for path in self.prefix.rglob("*") if path.is_file()}

    def everything(self):
        return sorted(str(path) for path in self.temporary.rglob("*")
                      if path != self.archive)

    def assert_refused(self, *words, component=None):
        component = component or self.component()
        before = self.everything()
        with self.assertRaises(python_runtime.Unusable) as raised:
            self.unpack(component)
        for word in words:
            self.assertIn(word, str(raised.exception))
        self.assertEqual(self.everything(), before, "something was left behind")

    def test_only_what_an_app_carries_is_written(self):
        self.unpack()
        self.assertEqual(self.written(),
                         {"python/bin/python3": b"interpreter", **KEPT})
        self.assertEqual([p for p in self.prefix.rglob("*") if p.is_symlink()], [])

    def test_nothing_but_the_python_folder_is_left_in_the_prefix(self):
        (self.prefix / "kept").write_text("kept")
        self.unpack()
        self.assertEqual(sorted(p.name for p in self.prefix.iterdir()), ["kept", "python"])
        for folder in ("python", "python/lib", "python/lib/python3.12/json"):
            self.assertEqual((self.prefix / folder).stat().st_mode & 0o777,
                             0o777 & ~self.umask(), folder)

    def umask(self):
        mask = os.umask(0)
        os.umask(mask)
        return mask

    def test_what_is_unpacked_must_be_what_sources_json_pins(self):
        files = {"python/bin/python3": b"interpreter", **KEPT}
        other = {**files, LIBRARY + "os.py": b"# other\n"}
        for pin in (pinned_tree(other), {**pinned_tree(files), "files": 3},
                    pinned_tree({**files, LIBRARY + "more.py": b""})):
            with self.subTest(pin=pin):
                self.assert_refused("not the pinned Python",
                                    pinned_tree(files)["sha256"],
                                    component=self.component(unpacked=pin))

    def test_an_unpack_without_a_content_pin_is_refused(self):
        self.assert_refused("does not pin", component=self.component(unpacked=None))

    def test_an_unpack_that_is_cut_short_leaves_nothing(self):
        write = python_runtime._write
        calls = []

        def stop_at_the_third(*arguments):
            if len(calls) == 2:
                raise KeyboardInterrupt
            calls.append(arguments)
            return write(*arguments)

        (self.prefix / "kept").write_text("kept")
        component = self.component()
        before = self.everything()
        with mock.patch.object(python_runtime, "_write", stop_at_the_third), \
                self.assertRaises(KeyboardInterrupt):
            self.unpack(component)
        self.assertEqual(self.everything(), before)

    def test_programs_stay_programs_and_other_files_are_plain(self):
        self.unpack()
        for name, mode in (("python/bin/python3", 0o755), (LIBRARY + "cgi.py", 0o755),
                           (LIBRARY + "os.py", 0o644)):
            self.assertEqual((self.prefix / name).stat().st_mode & 0o777, mode, name)

    def test_an_archive_that_is_not_the_pinned_one_is_not_unpacked(self):
        component = self.component(sha256="0" * 64)
        self.assert_refused("not the pinned", component=component)

    def test_a_python_folder_that_is_there_already_is_refused_and_left_alone(self):
        outside = self.temporary / "outside"
        outside.mkdir()
        for make in (lambda p: p.mkdir(), lambda p: p.symlink_to(outside),
                     lambda p: p.write_text("kept")):
            python = self.prefix / "python"
            make(python)
            self.assert_refused("there already")
            if python.is_dir() and not python.is_symlink():
                python.rmdir()
            else:
                python.unlink()

    def test_a_link_where_a_kept_file_belongs_is_refused(self):
        del self.members[LIBRARY + "os.py"]
        self.links[LIBRARY + "os.py"] = "/etc/hosts"
        self.assert_refused(LIBRARY + "os.py", "not an ordinary file")
        self.assertEqual([p for p in self.prefix.rglob("*") if p.is_symlink()], [])

    def test_a_name_that_leads_elsewhere_is_refused(self):
        for name in (LIBRARY + "../../../../escaped", LIBRARY + "json//twice",
                     LIBRARY + "./dot"):
            with self.subTest(name=name):
                self.prefix = self.temporary / f"prefix {len(self.everything())}"
                self.prefix.mkdir()
                self.members[name] = (b"escaped", 0o644)
                self.assert_refused(name)
                self.assertFalse(any(p.name == "escaped" for p in self.temporary.rglob("*")))
                del self.members[name]

    def test_an_archive_without_the_interpreter_or_the_licence_is_refused(self):
        for name in (self.INTERPRETER, LIBRARY + "LICENSE.txt"):
            with self.subTest(name=name):
                self.prefix = self.temporary / f"prefix without {Path(name).name}"
                self.prefix.mkdir()
                kept = self.members.pop(name)
                self.assert_refused(Path(name).name)
                self.members[name] = kept

    def test_pinned_text_must_be_the_archive_s_own(self):
        right = {LIBRARY + "os.py": digest(KEPT[LIBRARY + "os.py"]),
                 "python/bin/python3": digest(b"interpreter")}
        self.unpack(self.component(upstream_text=right))
        self.assertEqual(len(self.written()), len(KEPT) + 1)
        for name, value in ((LIBRARY + "os.py", "0" * 64),
                            (LIBRARY + "absent.py", "0" * 64)):
            with self.subTest(name=name):
                self.prefix = self.temporary / f"prefix for {Path(name).name}"
                self.prefix.mkdir()
                self.assert_refused(
                    name, component=self.component(upstream_text={name: value}))

    def test_the_command_unpacks_as_build_sh_calls_it(self):
        command = ["/usr/bin/python3", "-I", "-B",
                   str(ROOT / "scripts" / "tools" / "python_runtime.py")]
        self.component()  # a made-up archive is not the one in sources.json
        result = subprocess.run([*command, str(self.archive), str(self.prefix)],
                                capture_output=True, text=True, timeout=120)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("ERROR: ", result.stderr)
        self.assertIn("not the pinned", result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        self.assertEqual(list(self.prefix.iterdir()), [])


def app_scripts():
    """The files of the app's Runtime/scripts, as scripts/build-app.sh lists them."""
    text = (ROOT / "scripts" / "build-app.sh").read_text()
    return re.search(r"(?m)^for SCRIPT in (.+); do$", text).group(1).split()


# Runs under the bundled Python: imports everything that the app's Python code
# imports, wherever in a file the import is, and uses what is loaded only on use.
IMPORT_CHECK = r'''
import ast, importlib, io, json, pathlib, re, runpy, sys, tarfile, tempfile, zipfile
runtime = pathlib.Path(sys.argv[1])
sys.path.insert(0, str(runtime / "scripts"))  # where `webos` finds its helper modules
sources = {}
for path in [runtime / "webos", *sorted((runtime / "scripts").glob("*.py"))]:
    sources[path.name] = path.read_text()
    runpy.run_path(str(path), run_name="imported")  # its top level, not its command
for path in sorted((runtime / "scripts").glob("*.sh")):
    blocks = re.findall(r"(?s)<<'PY'\n(.*?)\nPY\n", path.read_text())
    for number, block in enumerate(blocks):
        sources[f"{path.name}#{number}"] = block
imported = {}
for name, source in sources.items():
    found = imported.setdefault(name, [])
    for node in ast.walk(ast.parse(source, name)):
        if isinstance(node, ast.Import):
            for alias in node.names:
                importlib.import_module(alias.name)
                found.append(alias.name)
        elif isinstance(node, ast.ImportFrom):
            assert node.level == 0, name
            module = importlib.import_module(node.module)
            for alias in node.names:
                if not hasattr(module, alias.name):
                    importlib.import_module(f"{node.module}.{alias.name}")
            found.append(node.module)
with tempfile.TemporaryDirectory() as temporary:
    folder = pathlib.Path(temporary)
    (folder / "data").write_bytes(b"data" * 100)
    with zipfile.ZipFile(folder / "a.zip", "w", zipfile.ZIP_DEFLATED) as archive:
        archive.write(folder / "data", "data")
    with zipfile.ZipFile(folder / "a.zip") as archive:
        assert archive.read("data") == b"data" * 100
    for kind in ("gz", "bz2", "xz"):
        with tarfile.open(folder / f"a.{kind}", f"w:{kind}") as archive:
            archive.add(folder / "data", "data")
        with tarfile.open(folder / f"a.{kind}") as archive:
            assert archive.extractfile("data").read() == b"data" * 100
import urllib.request
"example.org".encode("idna")
urllib.request.getproxies()
print(json.dumps(imported))
'''

# Runs under the bundled Python, with a server on this computer only.
SSL_CHECK = r'''
import json, socket, ssl, sys, threading
certificate, key = sys.argv[1:]
default = ssl.create_default_context()
report = {"verify_mode": default.verify_mode.name, "check_hostname": default.check_hostname,
          "authorities": default.cert_store_stats()["x509_ca"],
          "cafile": ssl.get_default_verify_paths().cafile}
server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
server.load_cert_chain(certificate, key)
listener = socket.socket()
listener.bind(("127.0.0.1", 0))
listener.listen()
def serve():
    while True:
        connection = listener.accept()[0]
        try:
            with server.wrap_socket(connection, server_side=True) as secured:
                secured.recv(1)
        except OSError:
            pass
threading.Thread(target=serve, daemon=True).start()
def attempt(context, name):
    try:
        with socket.create_connection(listener.getsockname(), timeout=30) as connection:
            with context.wrap_socket(connection, server_hostname=name) as secured:
                secured.send(b"x")
                return "accepted"
    except ssl.SSLCertVerificationError as error:
        return error.verify_message
report["untrusted"] = attempt(default, "localhost")
trusting = ssl.create_default_context(cafile=certificate)
report["trusted"] = attempt(trusting, "localhost")
report["other name"] = attempt(trusting, "example.org")
print(json.dumps(report))
'''


@unittest.skipUnless(TOOL_SOURCES and shutil.which("clang"),
                     "set WEBOS_TOOL_SOURCES to the folder with the pinned archives")
class BundledPythonTests(ToolsFixture, unittest.TestCase):
    """The pinned Python in an app: unpacked, bundled, signed with the app, and the
    app then copied to a folder with spaces and made read-only. The other tools are
    stand-ins, and nothing of it reaches the network."""

    @classmethod
    def setUpClass(cls):
        temporary = tempfile.TemporaryDirectory(prefix="webos python test ")
        cls.addClassCleanup(temporary.cleanup)
        fixture = ToolsFixture()
        fixture.make_folders(temporary.name)
        cls.folder = fixture.temporary
        cls.pin = python_pin()
        cls.archive = Path(TOOL_SOURCES) / fetch.file_name(cls.pin["url"])
        fixture.build_tools()
        fixture.build_firmware()
        fixture.build_licences()
        python_runtime.unpack(cls.archive, fixture.prefix, cls.pin)
        fixture.build_stamp()
        cls.prefix = fixture.prefix

        app = cls.folder / "built" / "Classic webOS.app"
        resources = app / "Contents" / "Resources"
        runtime = resources / "Runtime"
        (runtime / "scripts").mkdir(parents=True)
        (runtime / "configs").mkdir()
        shutil.copy2(ROOT / "webos", runtime / "webos")
        shutil.copy2(ROOT / "configs" / "versions.json", runtime / "configs")
        for name in app_scripts():
            shutil.copy2(ROOT / "scripts" / name, runtime / "scripts")
        bundle.bundle(fixture.prefix, resources / "Tools", resources / "Licences",
                      fixture.components)
        fixture.compile(app / "Contents" / "MacOS" / "WebOSEmulator",
                        "int main(void) { return 0; }")
        (app / "Contents" / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "io.github.heartu2.webosonmac",
            "CFBundleShortVersionString": "0.2.0",
            "CFBundleExecutable": "WebOSEmulator", "CFBundlePackageType": "APPL"}))
        subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True,
                       capture_output=True)
        cls.app = cls.folder / "A Folder With Spaces" / "Classic webOS.app"
        shutil.copytree(app, cls.app, symlinks=True)
        cls.addClassCleanup(cls.allow_writing, True)
        cls.allow_writing(False)
        cls.home = cls.folder / "home"
        cls.home.mkdir()

    @classmethod
    def allow_writing(cls, allowed):
        paths = [cls.app, *cls.app.rglob("*")]
        for path in paths if allowed else reversed(paths):
            mode = path.stat().st_mode
            path.chmod(mode | 0o200 if allowed else mode & ~0o222)

    def python(self, *arguments):
        """The app's own Python, told nothing about this computer."""
        interpreter = self.app / "Contents" / "Resources" / "Tools" / PYTHON_PROGRAM
        result = subprocess.run(
            [str(interpreter), "-B", *map(str, arguments)], capture_output=True,
            text=True, timeout=300, cwd=self.home,
            env={"PATH": "/usr/bin:/bin", "HOME": str(self.home)})
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def snapshot(self):
        return {path.relative_to(self.app).as_posix():
                (path.lstat().st_mode, path.lstat().st_mtime_ns,
                 digest(path.read_bytes()) if path.is_file() else None)
                for path in self.app.rglob("*")}

    def members(self):
        with tarfile.open(self.archive) as archive:
            return {member.name: archive.extractfile(member).read()
                    for member in archive if member.isreg()}

    def test_the_read_only_app_runs_python_and_webos_and_stays_as_it_was(self):
        before = self.snapshot()
        self.assertFalse(os.access(self.app / "Contents" / "Resources", os.W_OK))
        output = self.python("-c", "import argparse, json, tarfile, zipfile, urllib.request, "
                                   "hashlib, fcntl, runpy, sys; print(sys.prefix)")
        self.assertEqual(Path(output.strip()),
                         self.app / "Contents" / "Resources" / "Tools" / "python")
        listing = self.python(self.app / "Contents" / "Resources" / "Runtime" / "webos",
                              "list")
        for version in ("1.4.5", "2.2.4", "3.0.5"):
            self.assertRegex(listing, rf"(?m)^{re.escape(version)} +\d+x\d+ +missing ")
        self.assertEqual(self.snapshot(), before)
        verified = subprocess.run(
            ["codesign", "--verify", "--deep", "--strict", str(self.app)],
            capture_output=True, text=True)
        self.assertEqual(verified.returncode, 0, verified.stderr)

    def test_the_pin_is_what_unpacking_the_pinned_archive_writes(self):
        written = files_under(self.prefix / "python", self.prefix)
        self.assertEqual(pinned_tree(written), self.pin["unpacked"])
        # And what is written is the archive's own, the interpreter under its new name.
        members = self.members()
        differing = [name for name, content in written.items()
                     if members[name + ".12" if name == PYTHON_PROGRAM else name] != content]
        self.assertEqual(differing, [])
        for name, value in self.pin["upstream_text"].items():
            self.assertEqual(digest(written[name]), value, name)
        self.assertEqual(check.python_problems(self.prefix, self.pin), [])
        tools = self.app / "Contents" / "Resources" / "Tools"
        self.assertEqual(check.python_problems(tools, self.pin), [])

    def test_nothing_in_the_bundled_tools_depends_on_another_mac(self):
        tools = self.app / "Contents" / "Resources" / "Tools"
        self.assertEqual(check.link_problems(tools, check.ALLOWED), [])

    def test_only_the_pinned_files_hold_a_path_under_users(self):
        tools = self.app / "Contents" / "Resources" / "Tools"
        pinned = check.upstream_text(fetch.load(SOURCES))
        self.assertEqual(check.private_problems(tools, upstream=pinned), [])
        found = check.private_problems(tools)
        self.assertEqual({problem.split(": ")[0] for problem in found}, set(pinned), found)
        self.assertTrue(all("a path under /Users" in problem for problem in found), found)

    def test_every_bundled_python_file_is_the_archive_s_own(self):
        members = self.members()
        python = self.app / "Contents" / "Resources" / "Tools" / "python"
        differing = []
        for path in python.rglob("*"):
            if path.is_file():
                name = "python/" + path.relative_to(python).as_posix()
                source = name + ".12" if name == PYTHON_PROGRAM else name
                if members.get(source) != path.read_bytes():
                    differing.append(name)
        self.assertEqual(differing, [])
        self.assertIn(b"PYTHON SOFTWARE FOUNDATION",
                      (python / "lib" / "python3.12" / "LICENSE.txt").read_bytes())

    def test_what_the_app_does_not_need_is_not_there(self):
        python = self.app / "Contents" / "Resources" / "Tools" / "python"
        names = [path.relative_to(python).as_posix() for path in python.rglob("*")]
        unwanted = re.compile(r"(^|/)(test|idlelib|tkinter|turtledemo|ensurepip|__pycache__|"
                              r"pip([-0-9.][^/]*)?|turtle\.py|_tkinter[^/]*|[^/]*(tcl|tk9|itcl)[^/]*|"
                              r"include|config-3[^/]*|[^/]*\.dylib)(/|$)")
        self.assertEqual([name for name in names if unwanted.search(name)], [])
        self.assertEqual(sorted(n for n in names if n.startswith("bin/")), ["bin/python3"])
        self.assertEqual([p for p in python.rglob("*") if p.is_symlink()], [])

    def test_the_app_audit_accepts_the_bundled_python(self):
        inspect = runpy.run_path(str(ROOT / "scripts" / "audit-artifact.py"))["inspect"]
        starts = ("personal build path", "forbidden ", "development data",
                  "unexpected bundle symlink", "invalid application signature")
        self.assertEqual([p for p in inspect(self.app)["problems"]
                          if p.startswith(starts)], [])

    def test_everything_the_app_s_python_code_imports_is_there(self):
        script = self.folder / "check_imports.py"
        script.write_text(IMPORT_CHECK)
        before = self.snapshot()
        imported = json.loads(self.python(
            script, self.app / "Contents" / "Resources" / "Runtime"))
        expected = {name for name in app_scripts() if name.endswith(".py")} | {"webos"}
        self.assertTrue(expected <= set(imported), imported)
        self.assertTrue(any(name.startswith("make-devshell-image.sh#") for name in imported))
        self.assertIn("image_download", imported["webos"])
        self.assertIn("http.client", imported["image_download.py"])
        self.assertIn("ssl", imported["image_download.py"])
        self.assertIn("zlib", imported["webos"])
        self.assertEqual(self.snapshot(), before)

    def test_the_default_ssl_context_verifies_certificates(self):
        certificate, key = self.folder / "certificate.pem", self.folder / "key.pem"
        config = self.folder / "openssl.cnf"
        config.write_text("[req]\ndistinguished_name=name\nx509_extensions=extensions\n"
                          "prompt=no\n[name]\nCN=localhost\n[extensions]\n"
                          "basicConstraints=critical,CA:TRUE\n"
                          "subjectAltName=DNS:localhost\n")
        subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                        "-days", "2", "-config", str(config), "-keyout", str(key),
                        "-out", str(certificate)], check=True, capture_output=True)
        script = self.folder / "check_ssl.py"
        script.write_text(SSL_CHECK)
        report = json.loads(self.python(script, certificate, key))
        self.assertEqual(report["verify_mode"], "CERT_REQUIRED")
        self.assertTrue(report["check_hostname"])
        # macOS's own file, part of the system on every Mac.
        self.assertEqual(report["cafile"], "/private/etc/ssl/cert.pem")
        self.assertGreater(report["authorities"], 50)
        self.assertEqual(report["untrusted"], "self-signed certificate")
        self.assertEqual(report["trusted"], "accepted")
        self.assertIn("Hostname mismatch", report["other name"])

    def test_the_built_in_libraries_are_the_listed_versions(self):
        listed = {library["name"]: library["version"] for library in self.pin["includes"]}
        reported = json.loads(self.python("-c", (
            "import decimal, json, pyexpat, sqlite3, ssl; print(json.dumps({"
            "'openssl': ssl.OPENSSL_VERSION.split()[1], 'sqlite': sqlite3.sqlite_version, "
            "'expat': pyexpat.EXPAT_VERSION.split('_')[1], "
            "'mpdecimal': decimal.__libmpdec_version__}))")))
        self.assertEqual({name: listed[name] for name in reported}, reported)


if __name__ == "__main__":
    unittest.main()
