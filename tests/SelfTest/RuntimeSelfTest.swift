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
        // A live device is a process started with -pidfile naming this device's file.
        let liveDevice = Process(); liveDevice.executableURL = URL(fileURLWithPath: "/bin/bash")
        liveDevice.arguments = ["-c", "sleep 30; :", "bash", "-pidfile", a.pidFile.path]
        try liveDevice.run()
        defer { liveDevice.terminate() }
        try String(liveDevice.processIdentifier).write(to: a.pidFile, atomically: true, encoding: .utf8)
        for _ in 0..<50 where RunningMachine.running(pidFile: a.pidFile) == nil { Thread.sleep(forTimeInterval: 0.05) }
        var refusedLiveDevice = false
        do { try library.remove(first) } catch { refusedLiveDevice = true }
        liveDevice.terminate(); liveDevice.waitUntilExit()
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
        // A runtime that holds more under configs/ than the profiles (a display ROM built
        // in a working copy) must not pass it on: a device's own ROM is copied in later,
        // and one already there made every device creation fail.
        let cluttered = fixture.appendingPathComponent("cluttered runtime")
        try fm.copyItem(at: bundled.resolvingSymlinksInPath(), to: cluttered)
        let strayROM = "configs/vgabios/vgabios-stdvga-webos-480x800.bin"
        try library.privateDirectory(cluttered.appendingPathComponent(strayROM).deletingLastPathComponent())
        try Data(repeating: 0, count: 512).write(to: cluttered.appendingPathComponent(strayROM))
        let fromCluttered = fixture.appendingPathComponent("installed from a cluttered runtime")
        try library.installRuntime(from: cluttered, at: fromCluttered)
        try check("only the profiles are installed from configs/, so a device's display ROM can be copied in",
                  fileExists(fromCluttered.appendingPathComponent("configs/versions.json"))
                  && !fileExists(fromCluttered.appendingPathComponent(strayROM)))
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
        env > "\(launches.path)/.environment"
        printf '%s\\n' "$@" > "\(launches.path)/.$$"
        mv "\(launches.path)/.$$" "\(launches.path)/$$"
        exec /bin/sleep 30
        """
        try Data(standIn.utf8).write(to: machine.appendingPathComponent("qemu-system-i386"))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: machine.appendingPathComponent("qemu-system-i386").path)
        func started(_ launch: () -> Void) throws -> [String] {
            func visible() -> [URL] { entries(launches).filter { !$0.lastPathComponent.hasPrefix(".") } }
            let before = Set(visible().map { $0.lastPathComponent })
            launch()
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline {
                pumpRunLoop(0.1)
                for file in visible() where !before.contains(file.lastPathComponent) {
                    let arguments = try String(contentsOf: file).split(separator: "\n").map(String.init)
                    if arguments.contains("-netdev") { return arguments }
                }
            }
            throw RuntimeError(message: "the stand-in machine was not started")
        }
        func startedNetwork(_ launch: () -> Void) throws -> String {
            let arguments = try started(launch)
            guard let index = arguments.firstIndex(of: "-netdev"), index + 1 < arguments.count else { return "" }
            return arguments[index + 1]
        }
        func environment(_ text: String) -> [String: String] {
            var values: [String: String] = [:]
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2 { values[String(parts[0])] = String(parts[1]) }
            }
            return values
        }
        // What a user's shell could hand to the app. None of it may reach a tool.
        let hostile = ["PYTHONPATH", "PYTHONHOME", "PYTHONSTARTUP", "SSL_CERT_FILE", "SSL_CERT_DIR", "OPENSSL_CONF"]
        let restored = hostile.map { ($0, ProcessInfo.processInfo.environment[$0]) }
        for name in hostile { setenv(name, "/var/empty/hostile", 1) }
        defer { for (name, value) in restored { if let value { setenv(name, value, 1) } else { unsetenv(name) } } }
        func isClean(_ values: [String: String]) -> Bool {
            hostile.allSatisfy { values[$0] == nil }
                && values["PYTHONDONTWRITEBYTECODE"] == "1" && values["PYTHONNOUSERSITE"] == "1"
        }
        var streamed = ""
        try library.command("/bin/bash", ["-c", "printf '\\303'; sleep 0.5; printf '\\251 \\342\\202'; sleep 0.5; printf '\\254'"]) { streamed += $0 }
        try check("streamed output keeps a character that arrives in two pieces whole", streamed == "\u{E9} \u{20AC}")
        try check("a setup command receives no setting that would change what Python or OpenSSL load",
                  isClean(environment(try library.command("/usr/bin/env", []))))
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
            let testedArguments = try started { tested.start() }
            let testedEnvironment = environment(try String(contentsOf: launches.appendingPathComponent(".environment")))
            let testedNetwork = testedArguments.firstIndex(of: "-netdev").map { testedArguments[$0 + 1] } ?? ""
            stopAndWait(tested)
            try check("the machine is started without QEMU's own configuration file", testedArguments.contains("-no-user-config"))
            try check("the machine receives no setting that would change what its tools load", isClean(testedEnvironment))
            try check("the command-line self-test boots with guest internet blocked", testedNetwork.contains("restrict=on"))
            let emulator = try Emulator(root: root, version: "2.2.4")
            emulator.audioBackend = "none"
            emulator.echoesLog = false
            emulator.apply(GuestOptions(hostForwards: false, developerShell: false, offline: true))
            let before = try startedNetwork { emulator.start() }
            let shellForward = "webos224.shell-:2323"  // a private socket, not a TCP port
            let opened = try startedNetwork { emulator.restart(with: GuestOptions(hostForwards: false, developerShell: true, offline: false)) }
            let closed = try startedNetwork { emulator.restart(with: GuestOptions(hostForwards: false, developerShell: false, offline: true)) }
            func tcpForwards(_ network: String) -> [String] { network.split(separator: ",").map(String.init).filter { $0.hasPrefix("hostfwd=tcp:") }.sorted() }
            let ssh = try startedNetwork { emulator.restart(with: GuestOptions(hostForwards: true, developerShell: false, offline: true)) }
            let debug = try startedNetwork { emulator.restart(with: GuestOptions(hostForwards: false, developerShell: false, offline: true, debugForwards: true)) }
            let both = try startedNetwork { emulator.restart(with: GuestOptions(hostForwards: true, developerShell: false, offline: true, debugForwards: true)) }
            stopAndWait(emulator)
            let debugPorts = ["hostfwd=tcp:127.0.0.1:5511-:4411", "hostfwd=tcp:127.0.0.1:5512-:4412", "hostfwd=tcp:127.0.0.1:5580-:8080",
                              "hostfwd=tcp:127.0.0.1:5858-:5858", "hostfwd=tcp:127.0.0.1:9991-:9991"].sorted()
            try check("no TCP port is forwarded unless asked for", tcpForwards(before).isEmpty && tcpForwards(opened).isEmpty)
            try check("the SSH forward alone is the guest's port 22 on loopback", tcpForwards(ssh) == ["hostfwd=tcp:127.0.0.1:5522-:22"])
            try check("the developer ports alone are Luna bus, debugger, inspector and HTTP, and not SSH", tcpForwards(debug) == debugPorts)
            try check("both choices together forward both sets", tcpForwards(both) == (debugPorts + ["hostfwd=tcp:127.0.0.1:5522-:22"]).sorted())
            try check("restart applies a newly enabled developer shell and network setting",
                      !before.contains(shellForward) && opened.contains(shellForward) && !opened.contains("restrict=on"))
            try check("restart withdraws a disabled developer shell and blocks the network again",
                      !closed.contains(shellForward) && closed.contains("restrict=on"))
        }
        // A new overlay is built by a script, which starts more tools.
        let unbuilt = try library.create(name: "Overlay", version: "2.2.4")
        let overlayRoot = library.location(unbuilt.id)
        let overlayDisk = try library.paths(unbuilt).devDisk
        try fm.removeItem(at: overlayDisk)
        let overlayLog = fixture.appendingPathComponent("overlay environment")
        try Data("#!/bin/bash\nenv > \"\(overlayLog.path)\"\n: > \"$1\"\n".utf8)
            .write(to: overlayRoot.appendingPathComponent("scripts/make-devshell-image.sh"))
        try usingTools(in: machine) {
            let emulator = try Emulator(root: overlayRoot, version: "2.2.4")
            emulator.audioBackend = "none"
            emulator.echoesLog = false
            _ = try started { emulator.start() }
            stopAndWait(emulator)
            let values = environment(try String(contentsOf: overlayLog))
            try check("the overlay build searches the chosen tools first and keeps the same clean environment",
                      isClean(values) && values["WEBOS_VERSION"] == "2.2.4"
                      && values["PATH"]?.split(separator: ":").first.map(String.init) == machine.path)
        }

        // A saved state belongs to the emulator that saved it.
        final class Failures: EmulatorDelegate {
            var messages: [String] = []
            func emulator(_ e: Emulator, status: String) {}
            func emulator(_ e: Emulator, log: String) {}
            func emulator(_ e: Emulator, frame: CGImage, width: Int, height: Int) {}
            func emulator(_ e: Emulator, failed: String) { messages.append(failed) }
            func emulator(_ e: Emulator, bootedIn seconds: Double) {}
        }
        try usingTools(in: machine) {
            func refusal(changing keys: [String]) throws -> String {
                let emulator = try Emulator(root: root, version: "2.2.4")
                emulator.echoesLog = false
                let failures = Failures()
                emulator.delegate = failures
                var saved = try emulator.snapshotEnvironment()
                for key in keys { saved[key] = "as it was when saved" }
                try JSONSerialization.data(withJSONObject: saved).write(to: emulator.snapshotMetadataURL("old"))
                emulator.start(resume: "old")
                let deadline = Date().addingTimeInterval(15)
                while failures.messages.isEmpty && Date() < deadline { pumpRunLoop(0.1) }
                stopAndWait(emulator)
                return failures.messages.first ?? ""
            }
            for key in ["qemu_binary", "qemu_sha256"] {
                let message = try refusal(changing: [key])
                try check("a state saved with a different \(key) says so and says to press Start",
                          message.contains("saved with a different emulator") && message.contains("Press Start"))
            }
            let other = try refusal(changing: ["rom_sha256"])
            try check("a state refused for another reason still names it",
                      other.contains("incompatible (rom_sha256)") && !other.contains("different emulator"))
        }
        // Listing a stopped device's saved states starts qemu-img too.
        let listing = fixture.appendingPathComponent("listing tools")
        let listingLog = fixture.appendingPathComponent("listing environment")
        try library.privateDirectory(listing)
        try Data("#!/bin/bash\nenv > \"\(listingLog.path)\"\n".utf8).write(to: listing.appendingPathComponent("qemu-img"))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: listing.appendingPathComponent("qemu-img").path)
        try usingTools(in: listing) {
            _ = try Emulator(root: root, version: "2.2.4").quickSnapshotAvailable()
            try check("listing saved states gives qemu-img the same clean environment",
                      isClean(environment(try String(contentsOf: listingLog))))
        }
        try runToolLookupChecks(in: fixture, check: check)
        try runDownloadChecks(library: library, fixture: fixture, check: check)
        try runWelcomeChecks(fixture: fixture, check: check)

        let report: [String: Any] = ["suite": "native-runtime-library", "passed": results.count, "failed": 0, "checks": results, "scope": "fixture-only real qemu-img; no vendor images or VM boot"]
        print(String(data: try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
        return 0
    } catch {
        let report: [String: Any] = ["suite": "native-runtime-library", "passed": results.count, "failed": 1, "checks": results, "error": error.localizedDescription]
        print(String(data: try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
        return 1
    }
}

/// Where the app finds its tools, what it gives them and how it names them, on
/// made-up folders. Nothing is run.
private func runToolLookupChecks(in fixture: URL, check: (String, @autoclosure () throws -> Bool) throws -> Void) throws {
    let fm = FileManager.default
    func folder(_ path: String) -> URL { fixture.appendingPathComponent(path, isDirectory: true) }
    func write(_ file: URL, program: Bool = false) throws {
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("stand-in".utf8).write(to: file)
        try fm.setAttributes([.posixPermissions: program ? 0o755 : 0o644], ofItemAtPath: file.path)
    }
    let system = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    let example = URL(fileURLWithPath: "/A/Tools", isDirectory: true)

    try check("a program without a Tools folder beside it carries no tools", RuntimeDependencies.bundledTools == nil)
    let searched = RuntimeDependencies.searchDirectories(selected: "/s", bundled: example)
    try check("a chosen folder, then the app's own tools, then installed ones are searched",
              Array(searched.prefix(4)) == ["/s", "/A/Tools/bin", "/A/Tools/python/bin", "/opt/homebrew/bin"])
    try check("without a chosen folder the app's own tools come first", [nil, ""].allSatisfy {
        Array(RuntimeDependencies.searchDirectories(selected: $0, bundled: example).prefix(2)) == ["/A/Tools/bin", "/A/Tools/python/bin"]
    })
    try check("an app without its own tools searches the installed ones",
              RuntimeDependencies.searchDirectories(selected: nil, bundled: nil).first == "/opt/homebrew/bin")
    try check("an app with its own tools leaves installed copies off its children's PATH",
              RuntimeDependencies.childDirectories(selected: "/s", bundled: example, inherited: "/opt/homebrew/bin:/opt/local/bin")
                  == ["/s", "/A/Tools/bin", "/A/Tools/python/bin"] + system)
    try check("a chosen installed folder stays the first choice",
              RuntimeDependencies.childDirectories(selected: "/opt/homebrew/bin", bundled: example, inherited: nil)
                  == ["/opt/homebrew/bin", "/A/Tools/bin", "/A/Tools/python/bin"] + system)
    let developer = RuntimeDependencies.childDirectories(selected: nil, bundled: nil, inherited: "relative::/opt/local/bin:/usr/bin")
    try check("a developer's own PATH is searched last",
              developer == RuntimeDependencies.searchDirectories(selected: nil, bundled: nil) + ["/opt/local/bin"])

    let dirty = ["HOME": "/h", "PYTHONPATH": "x", "PYTHONHOME": "x", "PYTHONSTARTUP": "x", "__PYVENV_LAUNCHER__": "x",
                 "DYLD_LIBRARY_PATH": "x", "DYLD_INSERT_LIBRARIES": "x",
                 "SSL_CERT_FILE": "x", "SSL_CERT_DIR": "x", "OPENSSL_CONF": "x", "PATH": "/old",
                 "BASH_ENV": "/tmp/startup.sh", "ENV": "/tmp/startup.sh", "BASH_FUNC_qemu-img%%": "() { echo borrowed; }",
                 "SHELLOPTS": "xtrace", "BASHOPTS": "extdebug", "PS4": "$(touch /tmp/injected)", "CDPATH": "/tmp",
                 "GLOBIGNORE": "*", "https_proxy": "http://proxy.invalid:3128", "LANG": "en_US.UTF-8", "LC_ALL": "C",
                 "TMPDIR": "/t", "WEBOS_E2FS_BIN": "/x"]
    let clean = RuntimeDependencies.childEnvironment(dirty, search: ["/one", "/two"])
    let kept: Set<String> = ["HOME", "PATH", "LANG", "LC_ALL", "TMPDIR", "WEBOS_E2FS_BIN"]
    try check("child processes keep ordinary settings and get the app's PATH",
              clean["HOME"] == "/h" && clean["PATH"] == "/one:/two" && clean["LANG"] == "en_US.UTF-8"
              && clean["LC_ALL"] == "C" && clean["TMPDIR"] == "/t" && clean["WEBOS_E2FS_BIN"] == "/x")
    try check("child processes receive nothing that would make them load other code or certificates",
              dirty.keys.filter { !kept.contains($0) }.allSatisfy { clean[$0] == nil })
    try check("the environment is an allow-list: a name nobody listed is not passed on",
              RuntimeDependencies.childEnvironment(["SOMETHING_NEW": "1", "HOME": "/h"], search: ["/one"])["SOMETHING_NEW"] == nil)
    // Real bash, as the scripts run: SHELLOPTS and PS4 once made it run a command from PS4 (xtrace).
    let probe = Process(); probe.executableURL = URL(fileURLWithPath: "/bin/bash"); probe.arguments = ["-c", "true"]
    probe.environment = RuntimeDependencies.childEnvironment(dirty, search: ["/usr/bin", "/bin"])
    let probeErrors = Pipe(); probe.standardError = probeErrors
    try probe.run(); probe.waitUntilExit()
    try check("bash started with that environment traces nothing and runs nothing from PS4",
              String(decoding: probeErrors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).isEmpty
              && !FileManager.default.fileExists(atPath: "/tmp/injected"))
    try check("shell scripts read no startup file and no exported function from the caller",
              clean["BASH_ENV"] == nil && clean["ENV"] == nil && !clean.keys.contains { $0.hasPrefix("BASH_FUNC_") })

    // A pid file outlives a crash, and its number can then belong to any program.
    let pidFolder = fm.temporaryDirectory.appendingPathComponent("pid-check-\(UUID().uuidString)")
    try fm.createDirectory(at: pidFolder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: pidFolder) }
    let pidFile = pidFolder.appendingPathComponent("webos224.pid")
    try Data("\(getpid())\n".utf8).write(to: pidFile)
    try check("a live process that is not this machine does not count as it (pid reuse)",
              RunningMachine.running(pidFile: pidFile) == nil && !RunningMachine.owns(pid: getpid(), pidFile: pidFile))
    func program(pidFile named: URL) throws -> Process {
        // Started as the machine is: with `-pidfile <file>` among its arguments.
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "sleep 30; :", "bash", "-pidfile", named.path]
        try p.run(); return p
    }
    let runningMachine = try program(pidFile: pidFile)
    let otherMachine = try program(pidFile: pidFolder.appendingPathComponent("webos305.pid"))
    defer { runningMachine.terminate(); otherMachine.terminate() }
    for _ in 0..<50 where RunningMachine.owns(pid: runningMachine.processIdentifier, pidFile: pidFile) == false { Thread.sleep(forTimeInterval: 0.05) }
    try Data("\(runningMachine.processIdentifier)\n".utf8).write(to: pidFile)
    try check("the process started with this pid file is the machine; one started with another device's is not",
              RunningMachine.running(pidFile: pidFile) == runningMachine.processIdentifier
              && !RunningMachine.owns(pid: otherMachine.processIdentifier, pidFile: pidFile))
    runningMachine.terminate(); runningMachine.waitUntilExit()
    try check("once it has ended, its pid file no longer says it is running",
              RunningMachine.running(pidFile: pidFile) == nil)

    // A ':' in the app's folder or in a chosen tools folder would split the PATH given to the scripts.
    let colonApp = URL(fileURLWithPath: "/Volumes/Apps: old/Classic webOS.app/Contents/Resources/Tools")
    let colonProblem = RuntimeDependencies.placementProblem(selected: nil, bundled: colonApp)
    try check("an app in a folder whose name has ':' says plainly to move it, rather than running with a broken PATH",
              colonProblem?.contains("Move the app to a folder whose name has no \u{201C}/\u{201D} or \u{201C}:\u{201D}") == true
              && RuntimeDependencies.placementProblem(selected: nil, bundled: example) == nil
              && RuntimeDependencies.placementProblem(selected: nil, bundled: nil) == nil)
    try check("a chosen tools folder whose name has ':' is named, with what to do instead",
              RuntimeDependencies.placementProblem(selected: "/Volumes/Tools: 2", bundled: example)?.contains("/Volumes/Tools: 2") == true
              && RuntimeDependencies.placementProblem(selected: "/Volumes/Tools", bundled: example) == nil)
    try check("that problem is the one reported, before any missing file",
              RuntimeDependencies.problem(placement: colonProblem, missing: ["Reinstall the app: bin/qemu-img is missing from it."], bundled: true) == colonProblem)

    try check("Python is told to write nothing and to ignore the user's packages",
              clean["PYTHONDONTWRITEBYTECODE"] == "1" && clean["PYTHONNOUSERSITE"] == "1" && clean["PYTHONUNBUFFERED"] == "1")

    // A made-up set of carried tools, as bundle.py lays them out.
    let carried = folder("An App.app/Contents/Resources/Tools")
    let programs = ["bin/qemu-system-i386", "bin/qemu-img", "bin/debugfs", "bin/e2fsck", "python/bin/python3"]
    let data = ["lib/libfixture.dylib", "python/lib/python3.12/os.py", "share/qemu/bios-256k.bin", "share/qemu/vgabios-stdvga.bin"]
    func makeCarried() throws {
        for file in programs { try write(carried.appendingPathComponent(file), program: true) }
        for file in data { try write(carried.appendingPathComponent(file)) }
        let listing = Dictionary(uniqueKeysWithValues: (programs + data).map { ($0, ["name": "fixture"]) })
        try JSONSerialization.data(withJSONObject: listing).write(to: carried.appendingPathComponent("COMPONENTS.json"))
    }
    try makeCarried()
    let installed = folder("installed/bin")
    for name in ["qemu-img", "debugfs", "python3", "webos-fixture-tool"] { try write(installed.appendingPathComponent(name), program: true) }
    let chosen = folder("chosen")
    try write(chosen.appendingPathComponent("qemu-img"), program: true)
    func found(_ name: String, selected: String? = nil, bundled: URL? = carried) -> String? {
        RuntimeDependencies.executable(name, selected: selected, bundled: bundled, inherited: installed.path)
    }
    try check("each carried tool is the one used, Python included",
              found("qemu-img") == carried.path + "/bin/qemu-img" && found("python3") == carried.path + "/python/bin/python3")
    try check("a chosen folder comes before the carried tools, and they fill its gaps",
              found("qemu-img", selected: chosen.path) == chosen.path + "/qemu-img"
              && found("debugfs", selected: chosen.path) == carried.path + "/bin/debugfs")
    try fm.removeItem(at: carried.appendingPathComponent("bin/debugfs"))
    try check("nothing installed stands in for a missing carried tool", found("debugfs") == nil)
    try check("an app without its own tools still finds a tool on the developer's PATH",
              found("webos-fixture-tool", bundled: nil) == installed.path + "/webos-fixture-tool")

    // Firmware.
    let own = carried.appendingPathComponent("share/qemu")
    try makeCarried()
    let other = folder("other qemu")
    try write(other.appendingPathComponent("bin/qemu-system-i386"), program: true)
    for name in ["bios-256k.bin", "vgabios-stdvga.bin"] { try write(other.appendingPathComponent("share/qemu/\(name)")) }
    let otherFirmware = other.appendingPathComponent("share/qemu")
    let environmentFirmware = ["QEMU_VGABIOS": otherFirmware.appendingPathComponent("vgabios-stdvga.bin").path]
    func firmware(chosen: String? = nil, selected: String? = nil, bundled: URL? = carried) -> String? {
        RuntimeDependencies.firmwareDirectory(chosen: chosen, selected: selected, bundled: bundled, environment: environmentFirmware)?
            .resolvingSymlinksInPath().path
    }
    let ownPath = own.resolvingSymlinksInPath().path, otherPath = otherFirmware.resolvingSymlinksInPath().path
    try check("carried firmware comes before any the environment names", firmware() == ownPath && firmware(chosen: "") == ownPath)
    try check("a chosen firmware folder comes before the carried one", firmware(chosen: otherFirmware.path) == otherPath)
    try check("a QEMU from a chosen folder brings its own firmware",
              firmware(selected: other.appendingPathComponent("bin").path) == otherPath && firmware(selected: chosen.path) == ownPath)
    try check("an app without its own tools still takes the firmware the environment names", firmware(bundled: nil) == otherPath)
    try fm.removeItem(at: own.appendingPathComponent("bios-256k.bin"))
    try check("no installed firmware stands in for missing carried firmware", firmware() == nil)

    // What the scripts are given.
    let inherited = ["HOME": "/h", "PATH": "/opt/homebrew/bin", "WEBOS_E2FS_BIN": "/x", "QEMU_VGABIOS": "/x/rom", "WEBOS_BUNDLED_TOOLS": "/x"]
    let withOwn = RuntimeDependencies.toolEnvironment(inherited, selected: nil, bundled: carried, firmware: own)
    try check("scripts of an app with its own tools are told of them and use no other",
              withOwn["WEBOS_BUNDLED_TOOLS"] == carried.path && withOwn["WEBOS_E2FS_BIN"] == nil
              && withOwn["QEMU_VGABIOS"] == own.appendingPathComponent("vgabios-stdvga.bin").path
              && withOwn["PATH"] == ([carried.path + "/bin", carried.path + "/python/bin"] + system).joined(separator: ":")
              && RuntimeDependencies.toolEnvironment(inherited, selected: nil, bundled: carried, firmware: nil)["QEMU_VGABIOS"] == nil)
    let without = RuntimeDependencies.toolEnvironment(inherited, selected: nil, bundled: nil, firmware: nil)
    try check("a developer's tool settings are kept",
              without["WEBOS_E2FS_BIN"] == "/x" && without["QEMU_VGABIOS"] == "/x/rom" && without["WEBOS_BUNDLED_TOOLS"] == nil
              && without["PATH"]?.hasPrefix("/opt/homebrew/bin:") == true)

    // Saved states name the carried emulator the same wherever the app is.
    let moved = folder("Somewhere Else/An App.app/Contents/Resources/Tools")
    try write(moved.appendingPathComponent("bin/qemu-system-i386"), program: true)
    let link = folder("harness")
    try fm.createDirectory(at: link, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: link.appendingPathComponent("Tools"), withDestinationURL: carried)
    func name(_ binary: URL, _ bundled: URL?) -> String { RuntimeDependencies.snapshotBinaryName(binary, bundled: bundled) }
    let machine = "bin/qemu-system-i386"
    try check("the carried emulator has one name from any app location, also through a link",
              [name(carried.appendingPathComponent(machine), carried), name(moved.appendingPathComponent(machine), moved),
               name(link.appendingPathComponent("Tools/" + machine), link.appendingPathComponent("Tools")),
               name(carried.appendingPathComponent(machine), link.appendingPathComponent("Tools")),
               name(URL(fileURLWithPath: "/A/Tools/" + machine), example)] == Array(repeating: "bundled", count: 5))
    let elsewhere = other.appendingPathComponent(machine)
    let pointer = folder("pointer")
    try fm.createDirectory(at: pointer, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: pointer.appendingPathComponent("qemu"), withDestinationURL: elsewhere)
    try check("any other emulator is named by its resolved path",
              name(pointer.appendingPathComponent("qemu"), carried) == elsewhere.resolvingSymlinksInPath().path
              && name(elsewhere, nil) == elsewhere.resolvingSymlinksInPath().path
              && name(URL(fileURLWithPath: "/A/ToolsToo/" + machine), example) == "/A/ToolsToo/" + machine)

    // A damaged app names what it lacks.
    func damage(selected: String? = nil, firmware: URL? = own) -> [String] {
        RuntimeDependencies.damage(selected: selected, bundled: carried, firmware: firmware)
    }
    func lacks(_ file: String) -> String { "Reinstall the app: \(file) is missing from it." }
    try makeCarried()
    try check("a complete set of carried tools lacks nothing", damage() == [])
    try fm.removeItem(at: carried.appendingPathComponent("lib/libfixture.dylib"))
    try check("a missing library is named", damage() == [lacks("lib/libfixture.dylib")])
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: carried.appendingPathComponent("python/bin/python3").path)
    try check("tools are named first, and one that cannot be run counts as missing",
              damage() == [lacks("python/bin/python3"), lacks("lib/libfixture.dylib")])
    try makeCarried()
    try fm.removeItem(at: carried.appendingPathComponent("bin/qemu-img"))
    try fm.removeItem(at: own.appendingPathComponent("bios-256k.bin"))
    try check("what a chosen folder replaces is not asked of the app",
              damage(selected: chosen.path, firmware: otherFirmware) == []
              && damage() == [lacks("bin/qemu-img"), lacks("share/qemu/bios-256k.bin")])
    try makeCarried()
    try fm.removeItem(at: carried.appendingPathComponent("COMPONENTS.json"))
    try check("a missing list of components is named", damage() == [lacks("COMPONENTS.json")])

    try check("a damaged app asks to be reinstalled, naming a file",
              RuntimeDependencies.problem(missing: [lacks("bin/qemu-img")], bundled: true) == lacks("bin/qemu-img")
              && RuntimeDependencies.problem(missing: [lacks("bin/qemu-img"), lacks("lib/a"), lacks("lib/b")], bundled: true)
                  == lacks("bin/qemu-img") + " (2 more files are missing too.)")
    let carriedText = RuntimeDependencies.aboutTools(bundled: true)
    try check("an app that carries its tools says they are included and where their licences are",
              carriedText.contains("QEMU") && carriedText.contains("included")
              && carriedText.contains("Contents/Resources/Licences") && !carriedText.contains("external"))
    // A locally built app carries the same text, so it may not say its own sources are published.
    try check("it says that releases publish the matching sources",
              carriedText.contains("Releases publish the matching sources."))
    try check("an app without its own tools says they are external dependencies",
              RuntimeDependencies.aboutTools(bundled: false)
                  == "QEMU and filesystem tools are external dependencies. Their providers retain their original licenses.")

    try check("an app without its own tools asks for the missing ones to be chosen",
              RuntimeDependencies.problem(missing: ["qemu-img", "e2fsck"], bundled: false)
                  == "Missing tools: qemu-img, e2fsck. Open Dependencies to configure them."
              && RuntimeDependencies.problem(missing: [], bundled: false) == nil
              && RuntimeDependencies.problem(missing: [], bundled: true) == nil)
}
