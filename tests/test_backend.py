# SPDX-FileCopyrightText: 2026 HEARTU2
# SPDX-License-Identifier: GPL-3.0-only
"""Backend behavior tests. Fixtures are temporary; no VM or user disk is opened."""
import argparse
import contextlib
import hashlib
import io
import os
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))


class BackendTests(unittest.TestCase):
    def setUp(self):
        self.cli = runpy.run_path(str(ROOT / "webos"))["main"].__globals__
        self.tmp = tempfile.TemporaryDirectory(prefix="webos backend test ")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_tar_prevalidates_traversal_and_links(self):
        for name, kind in [("../escape", tarfile.REGTYPE), ("link", tarfile.SYMTYPE),
                           ("hard", tarfile.LNKTYPE), ("device", tarfile.CHRTYPE)]:
            archive = self.root / "bad.tar"
            with tarfile.open(archive, "w") as tf:
                member = tarfile.TarInfo(name); member.type = kind; member.linkname = "../escape"
                tf.addfile(member)
            with self.assertRaises(RuntimeError):
                self.cli["safe_extract"](archive, self.root / "out")
            self.assertFalse((self.root / "escape").exists())

    def test_vm_lock_is_exclusive_and_outlives_launcher(self):
        self.cli["secure_ipc_base"] = lambda: str(self.root)
        child = None
        try:
            with self.cli["vm_execution_lock"]() as descriptor:
                child = subprocess.Popen([sys.executable, "-c",
                    "import os,sys;os.write(1,b'ready\\n');sys.stdin.read()"],
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, pass_fds=(descriptor,))
                self.assertEqual(child.stdout.readline(), b"ready\n")
                with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                    with self.cli["vm_execution_lock"](): self.fail("second launcher acquired VM lock")
                calls = []
                self.cli["_cmd_launch_locked"] = lambda *args: calls.append(args)
                with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                    self.cli["cmd_launch"](argparse.Namespace(version="2.2.4"))
                self.assertEqual(calls, [], "blocked launch must not build or remove another VM's IPC")
            # Launcher closed its descriptor; child still owns the inherited flock.
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                with self.cli["vm_execution_lock"](): self.fail("inherited lock released too early")
            child.stdin.close(); child.wait(timeout=5); child.stdout.close()
            with self.cli["vm_execution_lock"](): pass
        finally:
            if child is not None and child.poll() is None:
                child.terminate(); child.wait(timeout=5)
            if child is not None:
                if child.stdin and not child.stdin.closed: child.stdin.close()
                if child.stdout and not child.stdout.closed: child.stdout.close()

    def test_ipc_namespace_rejects_symlink_and_wrong_owner(self):
        directory = self.root / "ipc"
        self.cli["secure_ipc_base"](str(directory))
        self.assertEqual(directory.stat().st_mode & 0o777, 0o700)
        link = self.root / "redirect"; link.symlink_to(directory)
        with self.assertRaises(OSError): self.cli["secure_ipc_base"](str(link))
        real_stat = os.fstat
        def wrong_owner(fd):
            value = real_stat(fd)
            return argparse.Namespace(st_uid=os.getuid() + 1, st_mode=value.st_mode)
        with patch.object(os, "fstat", side_effect=wrong_owner):
            with self.assertRaises(RuntimeError): self.cli["secure_ipc_base"](str(directory))

    def test_rom_discovery_uses_private_qemu_prefix(self):
        # The ROM is open-source QEMU firmware; no vendor image fixture is used.
        qemu = shutil.which("qemu-system-i386")
        if not qemu: self.skipTest("QEMU firmware is not installed")
        candidates = [Path(qemu).parent.parent / "share/qemu/vgabios-stdvga.bin",
                      Path(qemu).resolve().parent.parent / "share/qemu/vgabios-stdvga.bin"]
        source = next((p for p in candidates if p.is_file()), None)
        if source is None: self.skipTest("QEMU firmware fixture unavailable")
        package = self.root / "private tools"
        (package / "bin").mkdir(parents=True); (package / "share/qemu").mkdir(parents=True)
        tool = package / "bin/qemu-system-i386"; tool.write_text("#!/bin/sh\nexit 0\n"); tool.chmod(0o700)
        shutil.copy2(source, package / "share/qemu/vgabios-stdvga.bin")
        checkout = self.root / "runtime"
        (checkout / "scripts").mkdir(parents=True)
        for script in ["build-vgabios.sh", "patch-vgabios.py"]:
            shutil.copy2(ROOT / "scripts" / script, checkout / "scripts" / script)
        environment = dict(os.environ, PATH=str(package / "bin") + ":" + os.environ.get("PATH", ""))
        environment.pop("QEMU_VGABIOS", None)
        result = subprocess.run(["/bin/bash", str(checkout / "scripts/build-vgabios.sh")],
                                env=environment, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(str(package / "share/qemu/vgabios-stdvga.bin"), result.stdout)
        self.assertEqual(len(list((checkout / "configs/vgabios").glob("*.bin"))), 3)

    def test_the_machine_is_started_without_qemu_configuration_files(self):
        # QEMU would otherwise read etc/qemu/qemu.conf beside itself.
        cfg = self.cli["version_cfg"]("2.2.4")
        self.cli["version_cfg"] = lambda _: cfg
        self.cli["ROOT"] = str(self.root)
        self.cli["STATE"] = str(self.root / "state")
        self.cli["LOGS"] = str(self.root / "logs")
        self.cli["IMAGES_WORK"] = str(self.root / "images/work")
        rom = self.root / cfg["qemu"]["vga_rom"]; rom.parent.mkdir(parents=True)
        rom.write_bytes(b"test ROM")
        disk = self.root / "device.qcow2"; disk.touch()
        iso = Path(self.cli["boot_iso_path"]("2.2.4", cfg)); iso.parent.mkdir(parents=True)
        iso.touch()
        cmd = self.cli["build_qemu_cmd"]("2.2.4", disk=str(disk))
        self.addCleanup(shutil.rmtree, Path(self.cli["paths"]("2.2.4")["qmp"]).parent, True)
        self.assertIn("-no-user-config", cmd)

    def test_zip_rejects_symlinks_and_absolute_paths(self):
        for name, mode in [("/outside", 0), ("../outside", 0), ("link", 0o120777)]:
            archive = self.root / "bad.zip"
            with zipfile.ZipFile(archive, "w") as zf:
                member = zipfile.ZipInfo(name); member.external_attr = mode << 16
                zf.writestr(member, "../outside")
            with self.assertRaises(RuntimeError):
                self.cli["safe_extract"](archive, self.root / "out", "zip")

    def test_qemu_network_defaults_and_private_state(self):
        cfg = self.cli["version_cfg"]("2.2.4")
        self.cli["version_cfg"] = lambda _: cfg
        self.cli["ROOT"] = str(self.root)
        self.cli["STATE"] = str(self.root / "state")
        self.cli["LOGS"] = str(self.root / "logs")
        self.cli["IMAGES_WORK"] = str(self.root / "images/work")
        rom = self.root / cfg["qemu"]["vga_rom"]; rom.parent.mkdir(parents=True)
        rom.write_bytes(b"test ROM")
        disk = self.root / "device.qcow2"; disk.touch()
        iso = Path(self.cli["boot_iso_path"]("2.2.4", cfg)); iso.parent.mkdir(parents=True)
        iso.touch()
        cmd = self.cli["build_qemu_cmd"]("2.2.4", disk=str(disk), offline=True)
        self.addCleanup(shutil.rmtree, Path(self.cli["paths"]("2.2.4")["qmp"]).parent, True)
        net = cmd[cmd.index("-netdev") + 1]
        self.assertIn("restrict=on", net)
        self.assertNotIn("hostfwd", net)
        self.assertEqual(os.stat(self.cli["STATE"]).st_mode & 0o777, 0o700)
        cmd = self.cli["build_qemu_cmd"]("2.2.4", disk=str(disk), dev=True)
        net = cmd[cmd.index("-netdev") + 1]
        # Touch and the root shell have no authentication, so they are reachable
        # only through sockets inside the owner-only runtime folder.
        ipc = Path(self.cli["paths"]("2.2.4")["qmp"]).parent
        self.assertIn(f"hostfwd=unix:{ipc}/webos224.touch-:2324", net)
        self.assertIn(f"hostfwd=unix:{ipc}/webos224.shell-:2323", net)
        self.assertNotIn("hostfwd=tcp", net)
        self.assertEqual(os.stat(ipc).st_mode & 0o777, 0o700)
        # A socket left by an earlier run would make the new forward fail.
        stale = [ipc / "webos224.touch", ipc / "webos224.shell"]
        for path in stale:
            path.touch()
        cmd = self.cli["build_qemu_cmd"]("2.2.4", disk=str(disk), dev=True, host_forwards=True)
        self.assertFalse(any(path.exists() for path in stale))
        net = cmd[cmd.index("-netdev") + 1]
        self.assertIn("hostfwd=tcp:127.0.0.1:5522-:22", net)
        self.assertNotRegex(net, r"hostfwd=tcp:[^,]*:232[34](,|$)")
        # --host-forwards is SSH only; the developer ports are a separate choice.
        self.assertEqual(net.count("hostfwd=tcp:"), 1)
        both = self.cli["build_qemu_cmd"]("2.2.4", disk=str(disk), dev=True, host_forwards=True, debug_forwards=True)
        both_net = both[both.index("-netdev") + 1]
        for host in ("5522", "5511", "5512", "5858", "9991", "5580"):
            self.assertIn(f"hostfwd=tcp:127.0.0.1:{host}-:", both_net)
        only = self.cli["build_qemu_cmd"]("2.2.4", disk=str(disk), dev=True, debug_forwards=True)
        self.assertNotIn(":5522-:22", only[only.index("-netdev") + 1])
        none = self.cli["build_qemu_cmd"]("2.2.4", disk=str(disk), dev=True)
        self.assertNotIn("hostfwd=tcp:", none[none.index("-netdev") + 1])

    def test_qmp_paths_match_native_hash_and_keep_legacy_fallback(self):
        self.cli["ROOT"] = str(self.root)
        p = self.cli["paths"]("2.2.4")
        digest = hashlib.sha256(str(self.root).encode()).digest()[:8].hex()
        self.assertEqual(p["qmp"], f"/tmp/classic-webos-{os.getuid()}/{digest}/webos224.qmp")
        self.assertLess(len(p["qmp"].encode()), 100)
        old = self.root / "legacy.qmp"; old.touch()
        new = self.root / "new.qmp"
        self.cli["paths"] = lambda _: {"qmp": str(new), "legacy_qmp": str(old)}
        self.cli["QMP"] = lambda path: path
        self.assertEqual(self.cli["qmp_for"]("2.2.4"), str(old))
        new.touch()
        self.assertEqual(self.cli["qmp_for"]("2.2.4"), str(new))
        self.assertTrue(old.exists())

    def test_guest_network_is_off_unless_requested(self):
        chosen = []
        def capture(*_, **options):
            chosen.append(options.get("offline"))
            raise SystemExit(0)
        self.cli.update(build_qemu_cmd=capture, pid_of=lambda _: None,
                        vm_execution_lock=lambda: contextlib.nullcontext(0),
                        devshell_needs_build=lambda _: False, IMAGES_WORK=str(self.root))
        (self.root / "webos224-devshell.qcow2").touch()
        commands = [["launch", "2.2.4"], ["devshell", "2.2.4"], ["resume", "2.2.4", "saved"],
                    ["quick-resume", "2.2.4", "--force"]]
        for command in commands:
            for flags, offline in [([], True), (["--offline"], True), (["--online"], False)]:
                with patch.object(sys, "argv", ["webos", *command, *flags]), \
                        contextlib.redirect_stdout(io.StringIO()), self.assertRaises(SystemExit):
                    self.cli["main"]()
                self.assertEqual(chosen.pop(), offline, command + flags)

    def test_stop_saves_guest_data_before_quitting(self):
        # webOS ignores the power button, so quitting alone is a power cut.
        sent = []
        class Machine:
            def cmd(self, name, **args):
                sent.append("+".join(k["data"] for k in args["keys"]) if name == "send-key" else name)
                if name == "query-blockstats":
                    return {"return": [{"stats": {"wr_bytes": 4096}}]}
                return {"return": {}}
        self.cli["qmp_for"] = lambda _: Machine()
        self.cli["pid_of"] = lambda _: None if "quit" in sent else 4242
        self.cli["paths"] = lambda _: {"pid": str(self.root / "pid")}
        self.cli["FLUSH_STEPS"] = tuple((keys, 0.01, 0.01, 1.0) for keys in
                                        (("alt", "sysrq", "s"), ("alt", "sysrq", "u")))
        with contextlib.redirect_stdout(io.StringIO()):
            self.cli["cmd_stop"](argparse.Namespace(version="2.2.4", timeout=0))
        self.assertEqual([name for name in sent if name != "query-blockstats"],
                         ["alt+sysrq+s", "alt+sysrq+u", "quit"])

    def test_offline_snapshots_act_on_the_disk_the_device_runs(self):
        # The app and devshell run the overlay; the plain working disk is separate.
        used = []
        self.cli.update(IMAGES_WORK=str(self.root), pid_of=lambda _: None)
        overlay = self.root / "webos224-devshell.qcow2"
        working = self.root / "webos224.qcow2"
        working.touch()
        def run(command, **_):
            used.append(command[-1])
            return subprocess.CompletedProcess(command, 0)
        def disks(*flags):
            used.clear()
            for command in (["snapshot", "2.2.4", "one"], ["restore", "2.2.4", "one"], ["snapshots", "2.2.4"]):
                with patch.object(sys, "argv", ["webos", *command, *flags]), \
                        contextlib.redirect_stdout(io.StringIO()):
                    self.cli["main"]()
            return set(used)
        with patch.object(self.cli["subprocess"], "run", run):
            self.assertEqual(disks(), {str(working)})
            overlay.touch()
            self.assertEqual(disks(), {str(overlay)})
            self.assertEqual(disks("--working"), {str(working)})

    def test_quick_save_refuses_a_machine_that_could_not_be_resumed(self):
        saved = []
        class Monitor:
            def hmp(self, line): saved.append(line); return {"return": ""}
            def close(self): pass
        self.cli.update(IMAGES_WORK=str(self.root), qmp_for=lambda _: Monitor(),
                        write_quick_metadata=lambda _: self.fail("metadata written"))
        for running in (str(self.root / "webos224.qcow2"), None):
            self.cli["_running_disk"] = lambda _: running
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                self.cli["cmd_quick_save"](argparse.Namespace(version="2.2.4"))
        self.assertEqual(saved, [])

    def test_snapshot_failure_never_writes_success_metadata(self):
        class Monitor:
            def hmp(self, line): return {"return": "Error: No space left on device\r\n"}
            def close(self): pass
        self.cli["qmp_for"] = lambda _: Monitor()
        self.cli["IMAGES_WORK"] = str(self.root)
        overlay = os.path.realpath(self.root / "webos224-devshell.qcow2")
        self.cli["_running_disk"] = lambda _: overlay
        writes = []
        self.cli["write_quick_metadata"] = lambda _: writes.append(True)
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
            self.cli["cmd_quick_save"](argparse.Namespace(version="2.2.4"))
        self.assertEqual(writes, [])

    def test_monitor_names_reject_command_and_option_injection(self):
        for name in ["", "-bad", "safe;quit", "two words", "a\nquit", "x" * 65]:
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                self.cli["validate_snapshot_name"](name)
        self.cli["validate_snapshot_name"]("resume_1-OK")

    def test_fallback_preserves_each_relative_delay(self):
        self.cli["open_touch"] = lambda _: None
        captured = []
        with patch.object(subprocess, "run", side_effect=lambda *a, **k: captured.append(k["input"])):
            self.cli["run_gesture"]("1.4.5", [(0, 1, 1, 1), (100000, 2, 2, 2),
                                               (100000, 3, 2, 2)], quiet=True)
        self.assertEqual(captured[0].count(b"sleep 0.100"), 2)

    def test_existing_disk_is_preserved_when_tooling_changes(self):
        disk = self.root / "device.qcow2"; disk.write_bytes(b"apps and snapshots")
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertFalse(self.cli["devshell_needs_build"](str(disk)))
        self.assertEqual(disk.read_bytes(), b"apps and snapshots")

    def test_cli_propagates_acceptance_failure(self):
        with patch.object(subprocess, "run", return_value=argparse.Namespace(returncode=7)):
            with self.assertRaises(SystemExit) as caught:
                self.cli["cmd_test"](None)
        self.assertEqual(caught.exception.code, 7)

    def test_binary_patch_checks_hash_and_expected_bytes(self):
        helper = runpy.run_path(str(ROOT / "scripts/patch-touchpanel.py"))["patch"]
        with self.assertRaises(ValueError): helper(b"unknown vendor binary", "2.2.4")
        with self.assertRaises(ValueError): helper(b"unknown vendor binary", "9.9")
        # Synthetic fixture exercises the real instruction patch, without vendor code.
        data = bytearray(0x1200)
        data[:18] = b"/dev/input/keypad0\0"
        for off, value in [(0x1144, "6683f81d"), (0x1168, "8b83a4820000"),
                           (0x0ec1, "3d83030000")]:
            data[off:off + len(bytes.fromhex(value))] = bytes.fromhex(value)
        helper.__globals__["SHA256"]["2.2.4"] = hashlib.sha256(data).hexdigest()
        out = helper(bytes(data), "2.2.4")
        self.assertEqual(len(out), len(data))
        self.assertEqual(out[0x1144:0x1148], bytes.fromhex("663d1001"))
        data[0x1144] ^= 1
        helper.__globals__["SHA256"]["2.2.4"] = hashlib.sha256(data).hexdigest()
        with self.assertRaises(ValueError): helper(bytes(data), "2.2.4")

    def test_explicit_rebuild_preserves_unique_recovery_copies(self):
        helper = runpy.run_path(str(ROOT / "scripts/overlay-guard.py"))
        base = self.root / "base"; base.write_bytes(b"pristine")
        dest = self.root / "device"; dest.write_bytes(b"first device with apps")
        generated = self.root / "new"; generated.write_bytes(b"updated compatibility")
        with self.assertRaises(ValueError): helper["validate"](base, dest)
        with patch.object(subprocess, "run", return_value=argparse.Namespace(returncode=1, stdout="")):
            helper["install"](base, dest, generated, True)
            generated.write_bytes(b"second update")
            helper["install"](base, dest, generated, True)
        copies = list(self.root.glob("device.recovery-*"))
        self.assertEqual(len(copies), 2)
        self.assertEqual({p.read_bytes() for p in copies},
                         {b"first device with apps", b"updated compatibility"})
        self.assertEqual(base.read_bytes(), b"pristine")

    def test_rebuild_refuses_open_disk_and_pristine_base(self):
        helper = runpy.run_path(str(ROOT / "scripts/overlay-guard.py"))
        base = self.root / "base"; base.write_bytes(b"base")
        dest = self.root / "device"; dest.write_bytes(b"user data")
        with self.assertRaises(ValueError): helper["validate"](base, base, True)
        with patch.object(subprocess, "run", return_value=argparse.Namespace(returncode=0, stdout="123")):
            with self.assertRaises(ValueError): helper["validate"](base, dest, True)
        self.assertEqual(dest.read_bytes(), b"user data")

    def setup_fixture(self):
        """Point `webos setup` at synthetic files; nothing real is read or run."""
        cfg = self.cli["load_config"]()["versions"]["2.2.4"]
        self.cli["ROOT"] = str(self.root)
        self.cli["IMAGES_ORIGINAL"] = str(self.root / "images" / "original")
        self.cli["IMAGES_WORK"] = str(self.root / "images" / "work")
        self.cli["STATE"] = str(self.root / "state")
        self.cli["pid_of"] = lambda ver: None
        self.cli["ensure_vga_rom"] = lambda ver: None

        def extract(archive, dest, archive_type="tar"):
            os.makedirs(dest, exist_ok=True)
            for name in (cfg["vmdk"], cfg["boot_iso"]):
                Path(dest, name).write_bytes(b"fixture")
        self.cli["safe_extract"] = extract
        return cfg, self.cli["paths"]("2.2.4")

    def run_setup(self, yes=False):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            try:
                self.cli["cmd_setup"](argparse.Namespace(version="2.2.4", yes=yes))
            finally:
                self.setup_output = out.getvalue()

    def test_interrupted_setup_never_leaves_a_partial_disk_in_place(self):
        cfg, paths = self.setup_fixture()
        Path(paths["ova"]).parent.mkdir(parents=True)
        Path(paths["ova"]).write_bytes(b"archive")
        self.cli["sha256_file"] = lambda path: cfg["ova_sha256"]
        import image_download
        patcher = patch.object(image_download, "plan", return_value=[])  # archive counts as verified
        patcher.start(); self.addCleanup(patcher.stop)
        for interrupted, disk in (("qemu-img", "base"), ("cp", "disk")):
            def run(command, **kwargs):
                if command[0] == interrupted:
                    Path(command[-1]).write_bytes(b"half")
                    raise KeyboardInterrupt
                Path(command[-1]).write_bytes(b"complete")
                return argparse.Namespace(returncode=0)
            with patch.object(subprocess, "run", side_effect=run):
                with self.assertRaises(KeyboardInterrupt):
                    self.run_setup()
            self.assertFalse(os.path.exists(paths[disk]), f"partial {disk} image left in place")
        def complete(command, **kwargs):
            Path(command[-1]).write_bytes(b"complete")
            return argparse.Namespace(returncode=0)
        with patch.object(subprocess, "run", side_effect=complete):
            self.run_setup()
        self.assertEqual(Path(paths["base"]).read_bytes(), b"complete")
        self.assertEqual(Path(paths["disk"]).read_bytes(), b"complete")
        self.assertEqual([p.name for p in (self.root / "work").glob("*partial*")], [])

    def test_download_is_verified_before_it_is_installed(self):
        cfg, paths = self.setup_fixture()
        import image_download as dl

        def fetch(item, report, **kwargs):
            raise dl.DownloadError("mismatch", "The downloaded file is not the expected image.")
        with patch.object(dl, "fetch", side_effect=fetch):
            with self.assertRaises(SystemExit):
                self.run_setup(yes=True)
        self.assertFalse(os.path.exists(paths["ova"]), "unverified archive would block a retry")
        self.assertEqual(os.listdir(self.root / "images" / "original"), [])

    def test_setup_asks_before_downloading_and_stops_without_a_terminal(self):
        cfg, paths = self.setup_fixture()
        import image_download as dl
        with patch.object(dl, "fetch") as fetch, patch.object(sys.stdin, "isatty", return_value=False):
            with self.assertRaises(SystemExit):
                self.run_setup()
        fetch.assert_not_called()
        self.assertIn("proprietary Palm/HP software hosted by third parties", self.setup_output)
        self.assertIn("gives you no rights", self.setup_output)
        self.assertIn("MiB from github.com", self.setup_output)
        # a "no" answer downloads nothing either
        with patch.object(dl, "fetch") as fetch, patch.object(sys.stdin, "isatty", return_value=True), \
                patch("builtins.input", return_value="n"):
            with self.assertRaises(SystemExit):
                self.run_setup()
        fetch.assert_not_called()

    def test_setup_with_yes_fetches_then_sets_up_and_present_files_ask_nothing(self):
        cfg, paths = self.setup_fixture()
        import image_download as dl
        self.cli["sha256_file"] = lambda path: cfg["ova_sha256"]
        fetched = []

        def fetch(item, report, **kwargs):
            fetched.append(item.version)
            item.path.parent.mkdir(parents=True, exist_ok=True)
            item.path.write_bytes(b"archive")
            return item.path

        def complete(command, **kwargs):
            Path(command[-1]).write_bytes(b"complete")
            return argparse.Namespace(returncode=0)
        with patch.object(dl, "fetch", side_effect=fetch), patch.object(subprocess, "run", side_effect=complete):
            self.run_setup(yes=True)
        self.assertEqual(fetched, ["2.2.4"])
        self.assertTrue(os.path.exists(paths["disk"]))
        # present and verified: nothing is asked and nothing is fetched
        with patch.object(dl, "plan", return_value=[]), patch.object(dl, "fetch") as again, \
                patch("builtins.input", side_effect=AssertionError("asked")), \
                patch.object(subprocess, "run", side_effect=complete):
            self.run_setup()
        again.assert_not_called()

    def test_documents_contain_no_removal_commands(self):
        command = re.compile(r"^\s*(?:\$\s+)?(?:sudo\s+)?rm\s")
        offending = [f"{path.relative_to(ROOT)}:{number}"
                     for path in [*ROOT.glob("*.md"), *ROOT.glob("docs/*.md")]
                     for number, line in enumerate(path.read_text().splitlines(), 1)
                     if command.match(line)]
        self.assertEqual(offending, [], "documents must move files aside, never delete them")


class ScriptSafetyTests(unittest.TestCase):
    """Scripts must never remove a folder they did not create."""

    def test_a_failed_temporary_folder_removes_nothing(self):
        with tempfile.TemporaryDirectory(prefix="webos script safety ") as folder:
            tree = Path(folder) / "tree"
            (tree / "tests/behaviour").mkdir(parents=True)
            (tree / "tools").mkdir()
            shutil.copy2(ROOT / "tests/behaviour/run.sh", tree / "tests/behaviour/run.sh")
            failing = tree / "tools/mktemp"
            failing.write_text("#!/bin/sh\nexit 1\n")
            failing.chmod(0o755)
            (tree / "owner-file").write_text("keep")
            done = subprocess.run(["bash", str(tree / "tests/behaviour/run.sh")], cwd=tree,
                                  env=dict(os.environ, PATH=f"{tree / 'tools'}:{os.environ['PATH']}"),
                                  capture_output=True, text=True, timeout=60)
            self.assertNotEqual(done.returncode, 0)
            self.assertEqual((tree / "owner-file").read_text(), "keep")

    def test_no_script_builds_a_removal_target_inside_a_nested_substitution(self):
        scripts = [*(ROOT / "scripts").glob("*.sh"), *(ROOT / "tests").rglob("*.sh")]
        for script in scripts:
            self.assertNotRegex(script.read_text(), r'cd "\$\(mktemp', str(script.relative_to(ROOT)))


class AppToolTests(unittest.TestCase):
    """The preparation scripts of an app that carries its own tools. The app says so
    with WEBOS_BUNDLED_TOOLS and puts the tools on PATH; nothing else installed may
    stand in for them. Without it, a developer's installed tools are used."""

    HOMEBREW_E2FS = "/opt/homebrew/opt/e2fsprogs/sbin"
    SYSTEM = "/usr/bin:/bin:/usr/sbin:/sbin"

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="webos app tool test ")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.checkout = self.root / "runtime"
        (self.checkout / "scripts").mkdir(parents=True)
        self.tools = self.root / "Tools"
        self.tools.mkdir()

    def environment(self, bundled, path=SYSTEM, **extra):
        kept = {name: value for name, value in os.environ.items()
                if name not in ("QEMU_VGABIOS", "WEBOS_E2FS_BIN", "WEBOS_BUNDLED_TOOLS",
                                "WEBOS_VERSION")}
        if bundled:
            kept["WEBOS_BUNDLED_TOOLS"] = str(self.tools)
        return {**kept, "PATH": path, "PYTHONDONTWRITEBYTECODE": "1", **extra}

    def script(self, name):
        shutil.copy2(ROOT / "scripts" / name, self.checkout / "scripts" / name)
        return self.checkout / "scripts" / name

    def program(self, path, body):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(0o755)
        return path

    def guest_image_path(self, environment):
        with patch.dict(os.environ, environment, clear=True):
            module = runpy.run_path(str(ROOT / "scripts" / "guest_image.py"))
            return module["env"]()["PATH"].split(":")

    def test_guest_image_adds_no_installed_e2fsprogs_to_the_app_tools(self):
        self.assertEqual(self.guest_image_path(self.environment(True)), self.SYSTEM.split(":"))

    def test_guest_image_still_finds_homebrew_e2fsprogs_for_developers(self):
        self.assertEqual(self.guest_image_path(self.environment(False)),
                         [*self.SYSTEM.split(":"), self.HOMEBREW_E2FS])
        chosen = self.environment(False, WEBOS_E2FS_BIN="/chosen")
        self.assertEqual(self.guest_image_path(chosen)[0], "/chosen")

    def overlay_build(self, bundled, helpers=True):
        """Runs the overlay build up to its first guest edit, with a stand-in
        python3 that notes the PATH each call was given."""
        script = self.script("make-devshell-image.sh")
        base = self.checkout / "images/work/webos224-base.qcow2"
        base.parent.mkdir(parents=True, exist_ok=True)
        base.write_bytes(b"stand-in disk")
        if helpers:
            self.program(self.checkout / "guest/build/touchinject", "exit 0")
            (self.checkout / "guest/build/libwebos_touchshim.so").write_bytes(b"x")
        self.program(self.checkout / "scripts/build-touchinject.sh",
                     f": > '{self.root}/helpers built'\nexit 1")
        calls = self.root / "calls"
        self.program(self.root / "bin/python3",
                     f"""printf '%s\\n' "$PATH" >> '{calls}'
case "$1" in *guest_image.py) exit 7 ;; esac""")
        result = subprocess.run(
            ["/bin/bash", str(script), str(self.root / "out.qcow2")], capture_output=True,
            text=True, env=self.environment(bundled, f"{self.root}/bin:{self.SYSTEM}"))
        paths = calls.read_text().splitlines() if calls.exists() else []
        return result, [path.split(":") for path in paths]

    def test_overlay_build_adds_no_installed_e2fsprogs_to_the_app_tools(self):
        result, paths = self.overlay_build(bundled=True)
        self.assertEqual((result.returncode, len(paths)), (7, 2), result.stderr)
        self.assertNotIn(self.HOMEBREW_E2FS, paths[-1])

    def test_overlay_build_still_finds_homebrew_e2fsprogs_for_developers(self):
        result, paths = self.overlay_build(bundled=False)
        self.assertEqual((result.returncode, len(paths)), (7, 2), result.stderr)
        self.assertIn(self.HOMEBREW_E2FS, paths[-1])

    def test_an_app_never_builds_its_missing_guest_helpers(self):
        # That would need compilers that are installed separately.
        result, _ = self.overlay_build(bundled=True, helpers=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Reinstall the app", result.stderr)
        self.assertFalse((self.root / "helpers built").exists())

    def vgabios_build(self, bundled):
        script = self.script("build-vgabios.sh")
        self.script("patch-vgabios.py")
        return subprocess.run(["/bin/bash", str(script)], capture_output=True, text=True,
                              env=self.environment(bundled))

    def test_vgabios_build_never_borrows_installed_firmware_for_the_app(self):
        result = self.vgabios_build(bundled=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("Reinstall the app: share/qemu/vgabios-stdvga.bin is missing", result.stderr)
        self.assertFalse(list(self.checkout.glob("configs/vgabios/*.bin")))

    def installed_firmware(self):
        for prefix in ("/opt/homebrew", "/usr/local", "/usr"):
            found = Path(prefix) / "share/qemu/vgabios-stdvga.bin"
            if found.is_file():
                return found
        self.skipTest("no installed QEMU firmware")

    def test_vgabios_build_uses_the_app_firmware(self):
        source = self.installed_firmware()
        carried = self.tools / "share/qemu/vgabios-stdvga.bin"
        carried.parent.mkdir(parents=True)
        shutil.copyfile(source, carried)
        result = self.vgabios_build(bundled=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"source ROM: {carried};", result.stdout)

    def test_vgabios_build_still_finds_installed_firmware_for_developers(self):
        source = self.installed_firmware()
        result = self.vgabios_build(bundled=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"source ROM: {source};", result.stdout)


E2FS_BIN = Path("/opt/homebrew/opt/e2fsprogs/sbin")
if not (E2FS_BIN / "debugfs").is_file() and shutil.which("debugfs"):
    E2FS_BIN = Path(shutil.which("debugfs")).parent


@unittest.skipUnless((E2FS_BIN / "debugfs").is_file() and (E2FS_BIN / "mke2fs").is_file(),
                     "e2fsprogs not installed")
class GuestWriteTests(unittest.TestCase):
    """Offline guest edits on a small scratch ext3 filesystem, never a guest disk."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="webos guest write test ")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.part = self.root / "part.img"
        subprocess.run([str(E2FS_BIN / "mke2fs"), "-q", "-t", "ext3", "-F", str(self.part), "4M"], check=True)
        self.debugfs("mkdir /etc", write=True)

    def debugfs(self, request, write=False):
        return subprocess.run([str(E2FS_BIN / "debugfs"), *(["-w"] if write else []), "-R", request, str(self.part)],
                              check=True, capture_output=True, text=True).stdout

    def guest_image(self, *args):
        return subprocess.run([sys.executable, str(ROOT / "scripts/guest_image.py"), *map(str, args)],
                              capture_output=True, text=True)

    def host_file(self, name, data):
        path = self.root / name
        path.write_bytes(data)
        return path

    def test_install_writes_replaces_and_sets_the_mode(self):
        for data, mode, shown in [(b"first version\n", "0100755", "0755"),
                                  (b"a longer second version\n" * 100, "0100644", "0644")]:
            done = self.guest_image("install", self.part, self.host_file("job", data), "/etc/job", mode)
            self.assertEqual(done.returncode, 0, done.stderr)
            self.debugfs(f'dump /etc/job "{self.root / "back"}"')
            self.assertEqual((self.root / "back").read_bytes(), data)
            self.assertRegex(self.debugfs("stat /etc/job"), rf"Mode:\s+{shown}")

    def test_a_write_that_does_not_arrive_is_reported(self):
        too_big = self.host_file("too big", os.urandom(6 * 1024 * 1024))
        small = self.host_file("small", b"text\n")
        for source, guest in [(too_big, "/etc/too-big"), (small, "/no/such/folder/file")]:
            done = self.guest_image("install", self.part, source, guest, "0100644")
            self.assertNotEqual(done.returncode, 0, guest)
            self.assertIn("not verified", done.stderr)

    def test_a_damaged_filesystem_is_never_merged_into_a_disk(self):
        entry = bytearray(16)
        entry[4] = 0x83
        entry[8:12] = (63).to_bytes(4, "little")
        entry[12:16] = (self.part.stat().st_size // 512).to_bytes(4, "little")
        disk = self.root / "disk.raw"
        mbr = bytearray(512)
        mbr[446:462] = entry
        mbr[510:512] = b"\x55\xaa"
        original = bytes(mbr) + bytes(62 * 512) + bytes(self.part.stat().st_size)
        disk.write_bytes(original)
        self.debugfs("sif /etc links_count 7", write=True)
        done = self.guest_image("merge", disk, self.part)
        self.assertNotEqual(done.returncode, 0)
        self.assertEqual(disk.read_bytes(), original)

    def test_image_scripts_write_only_through_the_verified_command(self):
        for script in sorted((ROOT / "scripts").glob("*.sh")):
            self.assertNotRegex(script.read_text(), r"debugfs\s+-w", script.name)


if __name__ == "__main__":
    unittest.main()
