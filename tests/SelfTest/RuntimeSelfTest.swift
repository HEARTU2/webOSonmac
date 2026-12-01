// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

// No vendor images and no VM execution: exercise real qemu-img storage operations.
func runRuntimeSelfTest() -> Int32 {
    var results: [[String: Any]] = []
    let fm = FileManager.default
    let fixture = fm.temporaryDirectory.appendingPathComponent("classic webOS library test-\(UUID().uuidString)")
    let library = DeviceLibrary(root: fixture)
    defer { try? fm.removeItem(at: fixture) }
    func check(_ name: String, _ condition: @autoclosure () throws -> Bool) throws {
        guard try condition() else { throw RuntimeError(message: name) }
        results.append(["name": name, "pass": true])
    }
    do {
        try library.initialize()
        try check("private data root permissions", ((try fm.attributesOfItem(atPath: fixture.path))[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        let shared = try ConfigLoader.paths(root: library.sources, version: "2.2.4")
        try library.privateDirectory(shared.bootISO.deletingLastPathComponent())
        try Data("fixture ISO; not bootable".utf8).write(to: shared.bootISO)
        try library.privateDirectory(shared.vgaROM.deletingLastPathComponent())
        try Data(repeating: 0, count: 512).write(to: shared.vgaROM)
        try library.command("qemu-img", ["create", "-f", "qcow2", shared.base.path, "8M"])
        try library.command("qemu-img", ["create", "-f", "qcow2", shared.devDisk.path, "8M"])
        let first = try library.create(name: "First", version: "2.2.4")
        let second = try library.create(name: "Second", version: "2.2.4")
        let a = try library.paths(first), b = try library.paths(second)
        try check("same-version devices use independent UUID storage", first.id != second.id && a.devDisk != b.devDisk)
        let info = try library.command("qemu-img", ["info", "--output=json", a.devDisk.path])
        let backing = try JSONSerialization.jsonObject(with: Data(info.utf8)) as? [String: Any]
        try check("device overlay references shared immutable template", backing?["backing-filename"] as? String == shared.devDisk.path)
        try check("shared template write protection", ((try fm.attributesOfItem(atPath: shared.devDisk.path))[.posixPermissions] as? NSNumber)?.intValue == 0o400)
        if RuntimeDependencies.executable("qemu-io") != nil {
            try library.command("qemu-io", ["-f", "qcow2", "-c", "write -P 42 0 4096", a.devDisk.path])
            try library.command("qemu-io", ["-r", "-f", "qcow2", "-c", "read -P 0 0 4096", b.devDisk.path])
            try library.command("qemu-io", ["-r", "-f", "qcow2", "-c", "read -P 0 0 4096", shared.devDisk.path])
            try check("writing one device leaves sibling and backing bytes intact", true)
        }
        try library.command("qemu-img", ["snapshot", "-c", "fixture", a.devDisk.path])
        try String(getpid()).write(to: a.pidFile, atomically: true, encoding: .utf8)
        var refusedLiveDevice = false
        do { try library.remove(first) } catch { refusedLiveDevice = true }
        try fm.removeItem(at: a.pidFile)
        try check("library mutation refuses a live device PID", refusedLiveDevice && fileExists(a.devDisk))
        let lockFD = Darwin.open(fixture.appendingPathComponent("library.lock").path, O_RDWR)
        guard lockFD >= 0 else { throw RuntimeError(message: "test fixture lock open failed") }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { Darwin.close(lockFD); throw RuntimeError(message: "test fixture lock failed") }
        var refusedConcurrentMutation = false
        do { _ = try library.create(name: "Must not create", version: "2.2.4") } catch { refusedConcurrentMutation = true }
        flock(lockFD, LOCK_UN); Darwin.close(lockFD)
        try check("concurrent library mutation fails safely", refusedConcurrentMutation && (try library.records()).count == 2)
        let invalidArchive = fixture.appendingPathComponent("invalid.ova")
        try Data("invalid archive fixture".utf8).write(to: invalidArchive)
        var refusedBadChecksum = false
        do { try library.prepareArchive(invalidArchive, version: "2.2.4") } catch { refusedBadChecksum = true }
        try check("invalid archive rejected before import or extraction", refusedBadChecksum && !fileExists(shared.ova))
        // Watch the library while disk data is being copied: whatever is visible
        // then is what a crash at that moment would leave behind.
        let observed = fixture.appendingPathComponent("visible-during-copy.log")
        let shim = fixture.appendingPathComponent("shim tools")
        guard let imageTool = RuntimeDependencies.executable("qemu-img") else { throw RuntimeError(message: "qemu-img missing") }
        try library.privateDirectory(shim)
        let script = """
        #!/bin/bash
        if [ "$1" = convert ]; then ls "\(library.devices.path)"/*/device.json 2>/dev/null | wc -l >> "\(observed.path)"; fi
        exec "\(imageTool)" "$@"
        """
        try Data(script.utf8).write(to: shim.appendingPathComponent("qemu-img"))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shim.appendingPathComponent("qemu-img").path)
        func listedDevices() -> Int {
            ((try? fm.contentsOfDirectory(at: library.devices, includingPropertiesForKeys: nil)) ?? [])
                .filter { fileExists($0.appendingPathComponent("device.json")) }.count
        }
        // Prefers stand-in tools for one operation without saving any preference.
        func usingTools<T>(in directory: URL, _ operation: () throws -> T) throws -> T {
            let defaults = UserDefaults.standard, domain = UserDefaults.argumentDomain
            let saved = defaults.volatileDomain(forName: domain)
            func replace(_ values: [String: Any]) { defaults.removeVolatileDomain(forName: domain); defaults.setVolatileDomain(values, forName: domain) }
            replace(saved.merging(["DependencyDirectory": directory.path]) { _, new in new })
            defer { replace(saved) }
            return try operation()
        }
        func visibleDuringCopy(_ operation: () throws -> Void) throws -> [Int] {
            try usingTools(in: shim) {
                try? fm.removeItem(at: observed)
                try operation()
                return try String(contentsOf: observed).split(whereSeparator: { $0.isWhitespace }).compactMap { Int($0) }
            }
        }
        let beforeCopy = listedDevices()
        var copied: DeviceRecord?
        let duringCopy = try visibleDuringCopy { copied = try library.duplicate(first, name: "Duplicate") }
        try check("an unfinished duplicate is not visible while its data is copied", !duringCopy.isEmpty && duringCopy.allSatisfy { $0 == beforeCopy })
        guard let duplicate = copied else { throw RuntimeError(message: "duplicate returned no device") }
        let d = try library.paths(duplicate)
        try library.command("qemu-img", ["compare", "-f", "qcow2", "-F", "qcow2", a.devDisk.path, d.devDisk.path])
        let snapshots = try library.command("qemu-img", ["snapshot", "-l", d.devDisk.path])
        try check("duplicate preserves current disk data and excludes VM snapshots", !snapshots.contains("fixture"))
        var renamed = first; renamed.name = "Renamed"; try library.save(renamed)
        try check("rename preserves stable identifier", try library.records().first { $0.id == first.id }?.name == "Renamed")
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: library.devices.path)
        var resetRefused = false
        do { try library.reset(first) } catch { resetRefused = true }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: library.devices.path)
        try check("failed reset preparation preserves original metadata and disk", resetRefused && fileExists(a.devDisk) && (try library.records()).contains { $0.id == first.id })
        try library.reset(first)
        try check("reset retains device identity and independent sibling storage", fileExists(a.devDisk) && fileExists(b.devDisk) && (try library.records()).contains { $0.id == first.id })
        let backups = try fm.contentsOfDirectory(at: fixture.appendingPathComponent("Reset Backups"), includingPropertiesForKeys: nil)
        try check("reset preserves previous data in recoverable backup", backups.count == 1 && fileExists(backups[0].appendingPathComponent("images/work/webos224-devshell.qcow2")))
        try library.remove(second)
        try check("remove retains recoverable data without shared/sibling deletion", !fileExists(library.location(second.id)) && fileExists(fixture.appendingPathComponent("Removed Devices/\(second.id.uuidString.lowercased())/device.json")) && fileExists(shared.devDisk) && fileExists(a.devDisk))
        let broken = library.devices.appendingPathComponent(UUID().uuidString.lowercased())
        try library.privateDirectory(broken); try Data("broken".utf8).write(to: broken.appendingPathComponent("device.json"))
        try check("corrupt metadata leaves other devices accessible", try library.records().count == 2 && !library.recordWarnings.isEmpty)
        let romBytes = try Data(contentsOf: a.vgaROM)
        let helper = library.location(first.id).appendingPathComponent("webos")
        try Data("stale helper".utf8).write(to: helper)
        try library.installRuntime(at: library.location(first.id))
        try check("runtime refresh updates helpers and preserves generated resources", try Data(contentsOf: helper) != Data("stale helper".utf8) && Data(contentsOf: a.vgaROM) == romBytes && fileExists(a.devDisk))
        // The app may be reached through a link, as any copy under /tmp is.
        let bundled = DeviceLibrary.bundledRuntime!
        let link = fixture.appendingPathComponent("link to resources")
        try fm.createSymbolicLink(at: link, withDestinationURL: bundled.deletingLastPathComponent())
        let throughLink = fixture.appendingPathComponent("installed through a link")
        try library.installRuntime(from: link.appendingPathComponent(bundled.lastPathComponent), at: throughLink)
        try check("runtime files are installed when reached through a symbolic link",
                  ["webos", "configs/versions.json", "scripts/guest_image.py", "guest/build/touchinject"].allSatisfy {
                      fm.contentsEqual(atPath: throughLink.appendingPathComponent($0).path, andPath: bundled.appendingPathComponent($0).path)
                  })
        try check("IPC socket path stays within Darwin limits", a.qmp.path.utf8.count < 100 && a.qmp != b.qmp)
        let malformed = library.devices.appendingPathComponent("not-a-device")
        try library.privateDirectory(malformed)
        try check("non-device folders do not enter the library", try library.records().count == 2)
        let beforeImport = listedDevices()
        var migrated = 0
        let duringImport = try visibleDuringCopy { migrated = try library.migrate(from: library.location(first.id)) }
        try check("an unfinished import is not visible while its data is copied", !duringImport.isEmpty && duringImport.allSatisfy { $0 == beforeImport })
        try check("local profile migration copies data and preserves original", migrated == 1 && fileExists(a.devDisk) && (try library.records()).count == 3)
        func entries(_ folder: URL) -> [URL] { (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] }
        try check("completed operations leave nothing in staging", entries(library.staging).isEmpty)
        let listed = try library.records().count
        let leftover = library.staging.appendingPathComponent(UUID().uuidString.lowercased())
        try library.privateDirectory(leftover)
        try Data("unfinished disk".utf8).write(to: leftover.appendingPathComponent("partial.qcow2"))
        let heldFD = Darwin.open(fixture.appendingPathComponent("library.lock").path, O_RDWR)
        guard heldFD >= 0, flock(heldFD, LOCK_EX | LOCK_NB) == 0 else { throw RuntimeError(message: "test fixture lock failed") }
        try DeviceLibrary(root: fixture).initialize()
        try check("unfinished work is left alone while another operation holds the library", fileExists(leftover.appendingPathComponent("partial.qcow2")))
        flock(heldFD, LOCK_UN); Darwin.close(heldFD)
        let reopened = DeviceLibrary(root: fixture)
        try reopened.initialize()
        let kept = entries(reopened.interrupted)
        try check("interrupted work is set aside intact, reported and never listed",
                  entries(reopened.staging).isEmpty && kept.count == 1 && fileExists(kept[0].appendingPathComponent("partial.qcow2"))
                  && reopened.recoveryNotes.count == 1 && (try reopened.records()).count == listed)
        var splash = HomeScreenDetector()
        let pulses = (0..<200).map { [0.01, 0.04, 0.09, 0.02][$0 % 4] }
        try check("a pulsing boot splash is not taken for the home screen", !pulses.contains { splash.add($0) })
        var home = HomeScreenDetector()
        let early = (0..<11).map { _ in home.add(0.9) } + [home.add(0.02)] + (0..<11).map { _ in home.add(0.9) }
        try check("the home screen counts once it has stayed painted", !early.contains(true) && home.add(0.9))
        // One sample a second, as the app takes them.
        func firstReady(resumed: Bool = false, _ share: (Int) -> Double) -> Int? {
            var rule = ReadinessRule()
            return (1...200).first { rule.add(paintedShare: share($0), elapsed: Double($0), resumed: resumed) }
        }
        try check("a pulsing splash is not reported ready after the boot floor",
                  firstReady { pulses[$0 % pulses.count] }.map { $0 >= 150 } ?? true)
        try check("one bright moment on the splash is not reported ready", firstReady { $0 == 40 ? 0.9 : 0.02 } == nil)
        try check("a home screen is reported ready once it stays painted after the boot floor",
                  firstReady { $0 < 50 ? 0.02 : 0.9 } == 52 && firstReady { _ in 0.9 } == 38)
        try check("a dim home screen is still reported ready in the end", firstReady { _ in 0.2 } == 150)
        try check("a restored snapshot is ready as soon as it paints", firstReady(resumed: true) { $0 < 3 ? 0 : 0.2 } == 3)
        // A stand-in for QEMU that only records how it was started. No VM runs.
        let machine = fixture.appendingPathComponent("machine tools")
        let launches = fixture.appendingPathComponent("launches")
        try library.privateDirectory(machine); try library.privateDirectory(launches)
        let standIn = """
        #!/bin/bash
        printf '%s\\n' "$@" > "\(launches.path)/.$$"
        mv "\(launches.path)/.$$" "\(launches.path)/$$"
        exec /bin/sleep 30
        """
        try Data(standIn.utf8).write(to: machine.appendingPathComponent("qemu-system-i386"))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: machine.appendingPathComponent("qemu-system-i386").path)
        func startedNetwork(_ launch: () -> Void) throws -> String {
            func visible() -> [URL] { entries(launches).filter { !$0.lastPathComponent.hasPrefix(".") } }
            let before = Set(visible().map { $0.lastPathComponent })
            launch()
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline {
                pumpRunLoop(0.1)
                for file in visible() where !before.contains(file.lastPathComponent) {
                    let arguments = try String(contentsOf: file).split(separator: "\n").map(String.init)
                    if let index = arguments.firstIndex(of: "-netdev"), index + 1 < arguments.count { return arguments[index + 1] }
                }
            }
            throw RuntimeError(message: "the stand-in machine was not started")
        }
        func stopAndWait(_ emulator: Emulator) {
            var stopped = false
            emulator.stop { stopped = true }
            let deadline = Date().addingTimeInterval(15)
            while !stopped && Date() < deadline { pumpRunLoop(0.1) }
        }
        let root = library.location(first.id)
        try usingTools(in: machine) {
            let tested = try Emulator.forSelfTest(root: root, version: "2.2.4")
            tested.echoesLog = false
            let testedNetwork = try startedNetwork { tested.start() }
            stopAndWait(tested)
            try check("the command-line self-test boots with guest internet blocked", testedNetwork.contains("restrict=on"))
            let emulator = try Emulator(root: root, version: "2.2.4")
            emulator.audioBackend = "none"
            emulator.echoesLog = false
            emulator.apply(GuestOptions(hostForwards: false, developerShell: false, offline: true))
            let before = try startedNetwork { emulator.start() }
            let shellForward = "webos224.shell-:2323"  // a private socket, not a TCP port
            let opened = try startedNetwork { emulator.restart(with: GuestOptions(hostForwards: false, developerShell: true, offline: false)) }
            let closed = try startedNetwork { emulator.restart(with: GuestOptions(hostForwards: false, developerShell: false, offline: true)) }
            stopAndWait(emulator)
            try check("restart applies a newly enabled developer shell and network setting",
                      !before.contains(shellForward) && opened.contains(shellForward) && !opened.contains("restrict=on"))
            try check("restart withdraws a disabled developer shell and blocks the network again",
                      !closed.contains(shellForward) && closed.contains("restrict=on"))
        }
        let report: [String: Any] = ["suite": "native-runtime-library", "passed": results.count, "failed": 0, "checks": results, "scope": "fixture-only real qemu-img; no vendor images or VM boot"]
        print(String(data: try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
        return 0
    } catch {
        let report: [String: Any] = ["suite": "native-runtime-library", "passed": results.count, "failed": 1, "checks": results, "error": error.localizedDescription]
        print(String(data: try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
        return 1
    }
}
