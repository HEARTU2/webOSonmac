// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
// Drives the device library and the emulator through every operation against a
// stand-in machine, recording what each does. Run by tests/behaviour/run.sh, which
// compiles this with the app's own sources (without its entry point).
import AppKit
import ImageIO

func pumpRunLoop(_ seconds: Double) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
}

let work = URL(fileURLWithPath: CommandLine.arguments[1])
let traces = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TRACE_DIR"]!)
let fm = FileManager.default

func record(_ channel: String, _ line: String) {
    let file = traces.appendingPathComponent(channel)
    if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil) }
    let handle = try! FileHandle(forWritingTo: file)
    handle.seekToEndOfFile(); handle.write(Data((line + "\n").utf8)); try! handle.close()
}
func section(_ name: String) {
    for channel in ["library", "delegate", "launch", "control", "touch", "shell"] { record(channel, "## \(name)") }
}
func attempt(_ label: String, _ body: () throws -> String) {
    do { record("library", "\(label): \(try body())") } catch { record("library", "\(label) refused: \(error.localizedDescription)") }
}
func wait(_ label: String, _ timeout: Double = 20, until condition: () -> Bool) {
    let end = Date().addingTimeInterval(timeout)
    while !condition() && Date() < end { pumpRunLoop(0.05) }
    if !condition() { print("FAIL timed out waiting for \(label)"); exit(1) }
}

final class Recorder: EmulatorDelegate {
    var boots = 0
    var failures = 0
    private var sizes = Set<String>()
    var painted: Bool { !sizes.isEmpty }
    func emulator(_ e: Emulator, status: String) {
        // Progress counters and the child's exit notice depend on timing.
        if ["booting…", "restoring…", "stopped (exit"].contains(where: status.hasPrefix) { return }
        record("delegate", "status \(status)")
    }
    func emulator(_ e: Emulator, log: String) {
        for line in log.split(separator: "\n") where !line.hasPrefix("touch heartbeat") { record("delegate", "log \(line)") }
    }
    func emulator(_ e: Emulator, frame: CGImage, width: Int, height: Int) {
        if sizes.insert("\(width)x\(height)").inserted { record("delegate", "frame \(width)x\(height)") }
    }
    func emulator(_ e: Emulator, failed: String) { failures += 1; record("delegate", "failed \(failed)") }
    func emulator(_ e: Emulator, bootedIn seconds: Double) { boots += 1; record("delegate", "booted") }
}

// Stand-in tools are preferred through the volatile argument domain; nothing is saved.
let machine = work.appendingPathComponent("machine")
let defaults = UserDefaults.standard
var overrides = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
overrides["DependencyDirectory"] = machine.path
defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
defaults.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)

let library = DeviceLibrary(root: work.appendingPathComponent("fixture"))

func tree(_ folder: URL) {
    guard let items = fm.enumerator(atPath: folder.path) else { record("library", "tree: absent"); return }
    for case let relative as String in items.allObjects.sorted(by: { ($0 as! String) < ($1 as! String) }) {
        if relative.contains("__pycache__") { continue }
        let path = folder.appendingPathComponent(relative).path
        let attributes = try! fm.attributesOfItem(atPath: path)
        let mode = String((attributes[.posixPermissions] as! NSNumber).intValue, radix: 8)
        var note = ""
        switch attributes[.type] as! FileAttributeType {
        case .typeSymbolicLink: note = "link -> \(try! fm.destinationOfSymbolicLink(atPath: path))"
        case .typeDirectory: note = "folder \(mode)"
        default:
            note = "file \(mode)"
            if relative.hasSuffix(".qcow2"), let info = try? library.command("qemu-img", ["info", "-U", "--output=json", path]),
               let json = try? JSONSerialization.jsonObject(with: Data(info.utf8)) as? [String: Any] {
                note += " backing \(json["backing-filename"] as? String ?? "none")"
            }
            if relative.hasSuffix("device.json"), let data = fm.contents(atPath: path),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                note += " \(json.keys.sorted().joined(separator: ",")) name=\(json["name"]!) version=\(json["version"]!)"
            }
        }
        record("library", "  \(relative) \(note)")
    }
}

/// Device folders have random names, so list them in order of the device they hold.
func devices(_ folder: URL) {
    func key(_ child: URL) -> String {
        guard let data = fm.contents(atPath: child.appendingPathComponent("device.json").path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return String(child.lastPathComponent.prefix(8))
        }
        return "\(json["name"]!) \(json["version"]!)"
    }
    let children = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    for child in children.sorted(by: { key($0) < key($1) }) {
        record("library", " \(child.lastPathComponent)")
        tree(child)
    }
}

do {
    section("library setup")
    try library.initialize()
    tree(library.sources)
    for version in ["1.4.5", "2.2.4", "3.0.5"] {
        let shared = try ConfigLoader.paths(root: library.sources, version: version)
        try library.privateDirectory(shared.bootISO.deletingLastPathComponent())
        try Data("stand-in boot image".utf8).write(to: shared.bootISO)
        try library.privateDirectory(shared.vgaROM.deletingLastPathComponent())
        try Data(repeating: 0, count: 512).write(to: shared.vgaROM)
        for disk in [shared.base, shared.devDisk] where !fm.fileExists(atPath: disk.path) {
            try library.command("qemu-img", ["create", "-f", "qcow2", disk.path, "8M"])
        }
    }
    section("library operations")
    let alpha = try library.create(name: "Alpha", version: "2.2.4")
    let beta = try library.create(name: "Beta", version: "3.0.5")
    let gamma = try library.create(name: "Gamma", version: "1.4.5")
    let unnamed = try library.create(name: "   ", version: "2.2.4")
    record("library", "created: \([alpha, beta, gamma, unnamed].map(\.name))")
    attempt("create unknown version") { try library.create(name: "x", version: "9.9").name }
    let copy = try library.duplicate(alpha, name: "Alpha Copy")
    var renamed = copy; renamed.name = "Renamed"; try library.save(renamed)
    try library.reset(alpha)
    try library.remove(unnamed)
    let pid = try library.paths(beta).pidFile
    // A running device is a process started with -pidfile naming the device's file.
    let liveProcess = Process(); liveProcess.executableURL = URL(fileURLWithPath: "/bin/bash")
    liveProcess.arguments = ["-c", "sleep 30; :", "bash", "-pidfile", pid.path]
    try liveProcess.run()
    try String(liveProcess.processIdentifier).write(to: pid, atomically: true, encoding: .utf8)
    for _ in 0..<50 where RunningMachine.running(pidFile: pid) == nil { Thread.sleep(forTimeInterval: 0.05) }
    attempt("remove running device") { try library.remove(beta); return "removed" }
    liveProcess.terminate(); liveProcess.waitUntilExit()
    try fm.removeItem(at: pid)
    attempt("import") { "\(try library.migrate(from: library.location(gamma.id))) imported" }
    let bad = work.appendingPathComponent("bad.ova")
    try Data("not an archive".utf8).write(to: bad)
    attempt("wrong archive") { try library.prepareArchive(bad, version: "2.2.4"); return "accepted" }
    let leftover = library.staging.appendingPathComponent("leftover")
    try library.privateDirectory(leftover)
    try Data("unfinished".utf8).write(to: leftover.appendingPathComponent("part"))
    let reopened = DeviceLibrary(root: library.root)
    try reopened.initialize()
    record("library", "recovery notes: \(reopened.recoveryNotes.count)")
    record("library", "listed: \(try reopened.records().map { "\($0.name)/\($0.version)" })")
    record("library", "storage is counted: \(library.storage(alpha) > 0)")
    section("library result")
    for folder in ["Devices", "Removed Devices", "Reset Backups", "Interrupted Operations", "Staging"] {
        record("library", folder)
        devices(library.root.appendingPathComponent(folder))
    }

    // Every launch variation, started and stopped without waiting for a boot.
    var launches = 0
    func launched() -> Int {
        ((try? String(contentsOf: traces.appendingPathComponent("launch"))) ?? "").split(separator: "\n").filter { $0.hasPrefix("{") }.count
    }
    func finish(_ emulator: Emulator) {
        var stopped = false
        emulator.stop { stopped = true }
        wait("stop") { stopped && !emulator.running }
    }
    for device in [alpha, beta, gamma] {
        for overlay in [true, false] {
            for choice in 0..<8 {
                section("launch \(device.version) overlay=\(overlay) forwards=\(choice & 1 != 0) shell=\(choice & 2 != 0) offline=\(choice & 4 != 0)")
                let emulator = try Emulator(root: library.location(device.id), version: device.version)
                emulator.echoesLog = false
                emulator.useTouchOverlay = overlay
                emulator.apply(GuestOptions(hostForwards: choice & 1 != 0, developerShell: choice & 2 != 0, offline: choice & 4 != 0))
                launches = launched()
                emulator.start()
                wait("launch") { launched() > launches && emulator.running }
                finish(emulator)
            }
        }
        section("launch \(device.version) self-test")
        let emulator = try Emulator.forSelfTest(root: library.location(device.id), version: device.version)
        emulator.echoesLog = false
        launches = launched()
        emulator.start()
        wait("self-test launch") { launched() > launches && emulator.running }
        finish(emulator)
    }

    section("missing display ROM")
    let broken = Recorder()
    let brokenPaths = try library.paths(renamed)
    try fm.removeItem(at: brokenPaths.vgaROM)
    let refused = try Emulator(root: library.location(renamed.id), version: renamed.version)
    refused.delegate = broken; refused.echoesLog = false
    refused.start()
    wait("refusal") { broken.failures == 1 && !refused.isBusy }

    section("session")
    let session = Recorder()
    let emulator = try Emulator(root: library.location(alpha.id), version: alpha.version)
    emulator.delegate = session; emulator.echoesLog = false
    emulator.apply(GuestOptions(hostForwards: false, developerShell: false, offline: true))
    attempt("console while disabled") { try emulator.runConsole("echo no") }
    attempt("snapshot while stopped") { try emulator.saveSnapshot("early"); return "saved" }
    record("library", "quick snapshot before any save: \(emulator.quickSnapshotAvailable())")
    emulator.start()
    emulator.start()  // ignored while busy
    wait("cold boot", 60) { session.boots == 1 && emulator.touchReady }
    pumpRunLoop(0.5)
    emulator.touchDown(x: 10, y: 20); emulator.touchMove(x: 30, y: 40); emulator.touchUp()
    emulator.touchDown(x: -5, y: 9999); emulator.touchUp()
    emulator.touchMove(x: 1, y: 1)  // no gesture in progress
    emulator.sendKeys(["a", "spc"])
    emulator.sendKeys([])
    pumpRunLoop(1)
    let shot = work.appendingPathComponent("screen.png")
    try emulator.screenshot(to: shot)
    let source = CGImageSourceCreateWithURL(shot as CFURL, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    record("library", "screenshot \(image.width)x\(image.height), painted \(String(format: "%.1f", emulator.contentRatio))")
    attempt("save snapshot") { try emulator.saveSnapshot("t1"); return "saved" }
    attempt("list snapshots") { try emulator.listSnapshots() }
    attempt("restore snapshot") { try emulator.restoreSnapshot("t1"); return "restored" }
    pumpRunLoop(3)
    attempt("bad snapshot name") { try emulator.saveSnapshot("bad name"); return "saved" }
    attempt("restore unknown snapshot") { try emulator.restoreSnapshot("never"); return "restored" }
    record("library", "quick snapshot before quick save: \(emulator.quickSnapshotAvailable())")
    var saved: String?
    emulator.saveQuickState { if case .failure(let error) = $0 { saved = error.localizedDescription } else { saved = "saved" } }
    wait("quick save") { saved != nil }
    record("library", "quick save: \(saved!), available \(emulator.quickSnapshotAvailable())")
    let metadata = try library.paths(alpha).state.appendingPathComponent("webos224-quickresume-native.json")
    record("library", "metadata \(String(decoding: try Data(contentsOf: metadata), as: UTF8.self))")
    emulator.quickResume()
    wait("quick resume", 30) { session.boots == 2 && emulator.touchReady }
    pumpRunLoop(0.5)
    emulator.reset()
    pumpRunLoop(8)  // the guest saves its data, resets, and touch reconnects
    emulator.restart(with: GuestOptions(hostForwards: true, developerShell: true, offline: false))
    wait("restart", 60) { session.boots == 3 && emulator.touchReady }
    attempt("console") { try emulator.runConsole("echo hi") }
    let package = work.appendingPathComponent("sample.ipk")
    try Data("stand-in package".utf8).write(to: package)
    var installed: String?
    emulator.installIPK(at: package) { switch $0 { case .success(let out): installed = out; case .failure(let error): installed = error.localizedDescription } }
    wait("install") { installed != nil }
    record("library", "install: \(installed!)")
    finish(emulator)
    pumpRunLoop(0.5)
    record("library", "after stop: running \(emulator.running) busy \(emulator.isBusy) booted \(emulator.booted) touch \(emulator.touchReady)")
    tree(library.location(alpha.id).appendingPathComponent("state"))
    tree(library.location(alpha.id).appendingPathComponent("logs"))

    section("failures")
    func started(_ device: DeviceRecord, _ recorder: Recorder) throws -> Emulator {
        let machine = try Emulator(root: library.location(device.id), version: device.version)
        machine.delegate = recorder; machine.echoesLog = false
        machine.apply(GuestOptions(offline: true))
        return machine
    }
    // No snapshot to resume.
    let empty = Recorder()
    let fresh = try started(beta, empty)
    fresh.quickResume()
    wait("missing snapshot") { empty.failures == 1 }
    record("library", "after missing snapshot: running \(fresh.running) busy \(fresh.isBusy)")
    // A snapshot saved with a different display ROM is refused.
    let changed = Recorder()
    let resumed = try started(alpha, changed)
    let rom = try library.paths(alpha).vgaROM
    let original = try Data(contentsOf: rom)
    try (original + Data([1])).write(to: rom)
    resumed.quickResume()
    wait("incompatible snapshot") { changed.failures == 1 }
    resumed.start(resume: resumed.quickSnapshotName)
    wait("incompatible start") { changed.failures == 2 && !resumed.isBusy }
    try original.write(to: rom)
    // Only one device runs at a time, and a child that dies is noticed.
    let first = Recorder(), second = Recorder()
    let running = try started(alpha, first)
    running.start()
    // Its first frame too, or that report can land either side of the refusal below.
    wait("first device", 30) { running.touchReady && first.painted }
    let blocked = try started(beta, second)
    blocked.start()
    wait("second device refused") { second.failures == 1 && !blocked.isBusy }
    let pidText = try String(contentsOf: try library.paths(alpha).pidFile)
    kill(Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines))!, SIGKILL)
    wait("unexpected exit") { !running.running }
    record("library", "after unexpected exit: busy \(running.isBusy) booted \(running.booted)")
    blocked.start()
    wait("lock released", 30) { blocked.running }
    finish(blocked)
    finish(running)
    // An owner that lets go while stopping still hears that the machine stopped.
    let released = Recorder()
    var owner: Emulator? = try started(beta, released)
    owner!.start()
    wait("released device", 30) { owner!.touchReady && released.painted }
    var stopped = false
    owner!.stop { stopped = true }
    owner = nil
    wait("released stop") { stopped }
    pumpRunLoop(0.5)
    print("recorded")
    exit(0)
} catch {
    print("FAIL \(error.localizedDescription)")
    exit(1)
}
