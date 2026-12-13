// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - What a platform supplies

/// Where one machine keeps its state and how it is named.
package struct MachineSite {
    /// Names the machine in messages, for example a guest OS version.
    package let label: String
    package let state: URL
    package let logs: URL
    /// Emulator output is appended here.
    package let log: URL
    package let pidFile: URL
    /// Shown when another machine already holds the lock.
    package let busyMessage: String
    /// Control socket, two private directories below an existing trusted folder.
    package let controlSocket: URL
    package let displaySocket: URL
    /// Host ends of any guest services the platform forwards. Removed before a
    /// launch and after a stop.
    package let forwardSockets: [URL]

    package init(label: String, state: URL, logs: URL, log: URL, pidFile: URL, busyMessage: String, controlSocket: URL, displaySocket: URL,
                 forwardSockets: [URL] = []) {
        self.label = label
        self.state = state
        self.logs = logs
        self.log = log
        self.pidFile = pidFile
        self.busyMessage = busyMessage
        self.controlSocket = controlSocket
        self.displaySocket = displaySocket
        self.forwardSockets = forwardSockets
    }
}

/// The emulator process to start.
package struct LaunchCommand {
    package let executable: String
    package let arguments: [String]
    package let environment: [String: String]

    package init(executable: String, arguments: [String], environment: [String: String]) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }
}

/// Everything a session cannot know about its guest.
///
/// The session holds its platform weakly and keeps it alive only while work that
/// needs it is queued. Calls arrive on the session's queue unless noted.
package protocol MachinePlatform: AnyObject {
    var site: MachineSite { get }

    /// Refuse to start if something the machine needs is missing.
    func checkImages() throws
    /// Create anything the launch needs. Not called for a disk already in use.
    func prepareDisks(resume: String?) throws
    /// Describe the process to start.
    func launchCommand(resume: String?) throws -> LaunchCommand
    /// The display is connected; open any other channel to the guest.
    func displayConnected()
    /// Close the platform's channels before the machine is stopped.
    func machineWillStop()
    /// The guest was reset or replaced by a snapshot; reopen its channels.
    func guestWasReplaced()
    /// Keys that make a running guest save its data, sent before it is stopped or
    /// reset. Empty means the guest shuts down on the power button instead.
    var flushSteps: [FlushStep] { get }
    /// Whether the guest is usable, judged from the display and anything else.
    func guestIsReady(paintedShare: Double, elapsed: TimeInterval, resumed: Bool) -> Bool

    /// The disk that holds snapshots.
    var snapshotDisk: URL { get }
    /// `qemu-img`, if it can be found.
    func imageTool() -> String?
    /// The environment `qemu-img` runs in.
    var toolEnvironment: [String: String] { get }
    /// Facts that must be unchanged for a saved snapshot to be restored.
    func snapshotEnvironment() throws -> [String: String]
    func snapshotMetadataURL(_ name: String) -> URL

    // Reports, on the main queue except frames and display failures.
    func machine(status: String)
    func machine(log: String)
    func machine(frame: CGImage, width: Int, height: Int)
    func machine(failed: String)
    func machine(bootedIn seconds: Double)
}

extension MachinePlatform {
    package var flushSteps: [FlushStep] { [] }
    package var toolEnvironment: [String: String] { ProcessInfo.processInfo.environment }
}

// MARK: - A running machine

/// One emulator process with its control and display channels and snapshots.
/// Nothing here depends on which operating system the guest runs.
package final class MachineSession: NSObject, RFBDelegate {
    package weak var platform: MachinePlatform?

    // The interface reads these while the queue changes them.
    @Locked package private(set) var running = false
    @Locked package private(set) var isBusy = false
    @Locked package private(set) var booted = false
    @Locked package private(set) var frameSize: CGSize
    /// All blocking work belongs to this queue, and so does every change to the
    /// process and its channels.
    package let queue: DispatchQueue
    /// Off where standard output carries a machine-readable report.
    package var echoesLog = true

    private var process: Process?
    private var executionLock: VMExecutionLock?
    @Locked private var qmp: QMPClient? = nil
    @Locked private var vnc: RFBClient? = nil
    @Locked private var startTime: Date? = nil
    private var statusTimer: Timer?  // main thread only
    private var pendingResume: String?
    @Locked private var resumed = false
    @Locked private var probing = false

    package init(frameSize: CGSize, queueLabel: String) {
        _frameSize = Locked(wrappedValue: frameSize)
        queue = DispatchQueue(label: queueLabel, qos: .userInitiated)
        super.init()
    }

    // MARK: Keeping the platform alive

    /// Queue work that must finish even if the owner lets go of the platform.
    private func retaining(after delay: TimeInterval? = nil, _ work: @escaping (MachinePlatform) -> Void) {
        guard let platform else { return }
        if let delay { queue.asyncAfter(deadline: .now() + delay) { work(platform) } }
        else { queue.async { work(platform) } }
    }

    private func report(_ send: @escaping (MachinePlatform) -> Void) {
        guard let platform else { return }
        DispatchQueue.main.async { send(platform) }
    }

    package func status(_ text: String) { report { $0.machine(status: text) } }

    package func log(_ text: String) {
        if echoesLog { FileHandle.standardOutput.write(Data(text.utf8)) }
        report { $0.machine(log: text) }
    }

    private func fail(_ text: String) { report { $0.machine(failed: text) } }

    // MARK: - Lifecycle

    package func start(resume: String?) {
        guard !running, !isBusy else { return }
        isBusy = true
        retaining {
            self.pendingResume = resume
            self.startSync($0)
        }
    }

    private func startSync(_ platform: MachinePlatform) {
        let site = platform.site
        do {
            try FileManager.default.createDirectory(at: site.state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: site.logs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if !fileExists(site.log) { FileManager.default.createFile(atPath: site.log.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
            let ipcDirectory = site.controlSocket.deletingLastPathComponent()
            let namespaceDirectory = ipcDirectory.deletingLastPathComponent()
            try SecureIPC.prepare(base: namespaceDirectory.deletingLastPathComponent(),
                                  namespace: namespaceDirectory.lastPathComponent,
                                  device: ipcDirectory.lastPathComponent)
            executionLock = try VMExecutionLock(directory: namespaceDirectory, busyMessage: site.busyMessage)
            try platform.checkImages()
            if let pid = currentPID(site), processAlive(pid, site) {
                throw SocketError(message: "another \(site.label) VM is already running (pid \(pid))")
            }
            // Never rebuild a disk while a VM may hold it: the pid is checked first.
            try platform.prepareDisks(resume: pendingResume)
            try? FileManager.default.createDirectory(at: site.state, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: site.logs, withIntermediateDirectories: true)
            // A socket left by an earlier run would stop QEMU from creating its own.
            for socket in [site.controlSocket] + site.forwardSockets { try? FileManager.default.removeItem(at: socket) }
            try? FileManager.default.removeItem(at: site.pidFile)

            let resume = pendingResume
            let command = try platform.launchCommand(resume: resume)
            let log = site.log
            if !fileExists(log) { FileManager.default.createFile(atPath: log.path, contents: nil) }
            let fh = try FileHandle(forWritingTo: log)
            fh.seekToEndOfFile()
            fh.write(Data("\n=== app launch \(Date()) ===\n".utf8))

            let p = Process()
            p.executableURL = URL(fileURLWithPath: command.executable)
            p.arguments = command.arguments
            p.environment = command.environment
            p.standardInput = executionLock?.file
            p.standardOutput = fh
            p.standardError = fh
            p.terminationHandler = { [weak self] proc in
                guard let self, let owner = self.platform else { return }
                let code = proc.terminationStatus
                self.queue.async {
                    // A machine that was stopped or replaced meanwhile is not news.
                    guard self.process === proc else { return }
                    self.running = false
                    self.booted = false
                    self.isBusy = false
                    self.executionLock = nil
                    DispatchQueue.main.async { owner.machine(status: "stopped (exit \(code))") }
                }
            }
            try p.run()
            process = p
            running = true
            isBusy = false
            booted = false
            resumed = (resume != nil)
            pendingResume = nil
            startTime = Date()
            self.log("launched qemu pid \(p.processIdentifier) version \(site.label)\n")
            // Start the QMP/VNC clients after the sockets appear.
            connectClients()
            startStatusTimer()
        } catch {
            executionLock = nil
            isBusy = false
            fail(error.localizedDescription)
        }
    }

    private func currentPID(_ site: MachineSite) -> pid_t? {
        RunningMachine.pid(in: site.pidFile)
    }

    /// Whether `pid` is this machine: a number left in the pid file may belong to anything by now.
    private func processAlive(_ pid: pid_t, _ site: MachineSite) -> Bool {
        RunningMachine.owns(pid: pid, pidFile: site.pidFile)
    }

    private func connectClients() {
        queue.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, let platform = self.platform else { return }
            self.connectQMP(platform, attempt: 0)
        }
    }

    private func connectQMP(_ platform: MachinePlatform, attempt: Int) {
        guard running else { return }
        do {
            qmp = try QMPClient(path: platform.site.controlSocket.path)
            status("QEMU ready; connecting display…")
            connectVNC(platform, attempt: 0)
        } catch {
            if attempt < 50 {
                retaining(after: 0.2) { self.connectQMP($0, attempt: attempt + 1) }
            } else {
                fail("QMP did not appear: \(error.localizedDescription)")
            }
        }
    }

    private func connectVNC(_ platform: MachinePlatform, attempt: Int) {
        let c = RFBClient()
        c.delegate = self
        do {
            try c.connect(path: platform.site.displaySocket.path, timeout: 3)
            vnc = c
            status("display connected; booting guest…")
            platform.displayConnected()
        } catch {
            if attempt < 60 && running {
                retaining(after: 0.25) { self.connectVNC($0, attempt: attempt + 1) }
            } else {
                fail("VNC did not start: \(error.localizedDescription)")
            }
        }
    }

    private func startStatusTimer() {
        DispatchQueue.main.async {
            self.statusTimer?.invalidate()
            self.statusTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.pollStatus()
            }
        }
    }

    private func pollStatus() {
        guard running, let vnc, let platform else { return }
        if booted {
            return
        }
        if let t0 = startTime {
            platform.machine(status: String(format: resumed ? "restoring… %.0f s" : "booting… %.0f s",
                                            Date().timeIntervalSince(t0)))
        }
        guard !probing else { return }
        probing = true
        queue.async { [weak self] in
            guard let self, let platform = self.platform else { return }
            let ratio = vnc.contentRatio()
            let elapsed = self.startTime.map { Date().timeIntervalSince($0) } ?? 0
            let ready = platform.guestIsReady(paintedShare: ratio, elapsed: elapsed, resumed: self.resumed)
            self.probing = false
            // Decided here, so that a stop queued meanwhile cannot be undone.
            guard ready, self.running, !self.booted else { return }
            self.booted = true
            let secs = self.startTime.map { Date().timeIntervalSince($0) } ?? 0
            let label = self.resumed
                ? String(format: "resumed from snapshot (%.1f s)", secs)
                : String(format: "guest ready (%.1f s)", secs)
            DispatchQueue.main.async {
                platform.machine(status: label)
                platform.machine(bootedIn: secs)
            }
        }
    }

    package func stop(completion: (() -> Void)? = nil) {
        isBusy = true
        // Retain ownership until the child has stopped, including when the UI
        // switches devices and releases its reference to the machine.
        retaining {
            self.stopSync($0)
            if let completion { DispatchQueue.main.async(execute: completion) }
        }
    }

    private func stopSync(_ platform: MachinePlatform, graceful: Bool = true) {
        DispatchQueue.main.async { self.statusTimer?.invalidate() }
        platform.machineWillStop()
        vnc?.disconnect(); vnc = nil
        if let q = qmp {
            // Not graceful: the machine's state is about to be replaced.
            if graceful && !platform.flushSteps.isEmpty {
                // A machine that has already exited has nothing left to save.
                if process?.isRunning ?? false { flush(platform, q) }
            } else if graceful {
                _ = try? q.command("system_powerdown", timeout: 1)
                // A guest may ignore ACPI; do not make the UI wait the full CLI
                // timeout. Two seconds is enough when it does work.
                let deadline = Date().addingTimeInterval(2)
                while Date() < deadline && (process?.isRunning ?? false) {
                    Thread.sleep(forTimeInterval: 0.1)
                }
            }
            q.quit()
            let d2 = Date().addingTimeInterval(4)
            while Date() < d2 && (process?.isRunning ?? false) {
                Thread.sleep(forTimeInterval: 0.1)
            }
            q.close()
        }
        qmp = nil
        if let p = process, p.isRunning {
            log("QMP quit timed out; terminating only our child pid \(p.processIdentifier)\n")
            p.terminate()
            Thread.sleep(forTimeInterval: 0.5)
        }
        if let p = process, p.isRunning {
            // This PID is still our retained Process child; never signal a PID
            // read from disk or an unrelated QEMU instance.
            kill(p.processIdentifier, SIGKILL)
            p.waitUntilExit()
        }
        process = nil
        executionLock = nil
        running = false
        isBusy = false
        booted = false
        for socket in [platform.site.controlSocket] + platform.site.forwardSockets { try? FileManager.default.removeItem(at: socket) }
        status("stopped")
    }

    private func flush(_ platform: MachinePlatform, _ control: QMPClient) {
        status("saving guest data…")
        let saved = GuestFlush.run(platform.flushSteps, control: control) { self.process?.isRunning ?? false }
        log(saved ? "guest saved its data\n" : "warning: could not confirm that the guest saved its data; recent changes may be lost\n")
    }

    /// Stop, let the owner change settings, then start again.
    package func restart(applying settings: @escaping () -> Void) {
        guard !isBusy else { return }
        isBusy = true
        retaining {
            self.stopSync($0)
            settings()
            self.pendingResume = nil
            self.startSync($0)
        }
    }

    package func reset() {
        guard let qmp else { return }
        retaining {
            if !$0.flushSteps.isEmpty { self.flush($0, qmp) }
            _ = try? qmp.command("system_reset")
            self.log("sent system_reset\n")
            // Channels into the guest are reset with it; old descriptors are
            // stale even though a host socket may look open.
            $0.guestWasReplaced()
        }
    }

    // MARK: - Display and keys

    package func sendKeys(_ codes: [String]) {
        guard !codes.isEmpty, let qmp else { return }
        queue.async {
            let keys = codes.map { ["type": "qcode", "data": $0] as [String: String] }
            _ = try? qmp.command("send-key", ["keys": keys])
        }
    }

    package var contentRatio: Double { vnc?.contentRatio() ?? 0 }

    package func screenshot(to url: URL) throws {
        guard let vnc else { throw SocketError(message: "no display connection") }
        guard let image = vnc.snapshotImage() else {
            throw SocketError(message: "no frame received yet")
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw SocketError(message: "cannot create PNG")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw SocketError(message: "PNG write failed")
        }
    }

    // MARK: - Quick save and resume

    package let quickSnapshotName = "quickresume"

    package func saveQuickState(completion: @escaping (Result<Void, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self, self.platform != nil else { return }
            guard let qmp = self.qmp else {
                DispatchQueue.main.async { completion(.failure(SocketError(message: "not running"))) }
                return
            }
            do {
                let out = try qmp.hmp("savevm \(self.quickSnapshotName)")
                if out.lowercased().contains("error") {
                    throw SocketError(message: out)
                }
                try self.writeSnapshotMetadata(self.quickSnapshotName)
                self.log("quick snapshot saved\n")
                DispatchQueue.main.async { completion(.success(())) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    package func quickSnapshotAvailable() -> Bool {
        if let qmp, let out = try? qmp.hmp("info snapshots") {
            return out.contains(quickSnapshotName)
        }
        guard let platform else { return false }
        let p = Process()
        guard let executable = platform.imageTool() else { return false }
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = ["snapshot", "-l", platform.snapshotDisk.path]
        p.environment = platform.toolEnvironment
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return p.terminationStatus == 0 && out.split(separator: "\n").contains {
            $0.split(whereSeparator: { $0.isWhitespace }).contains(Substring(quickSnapshotName))
        }
    }

    package func quickResume() {
        guard !isBusy else { return }
        isBusy = true
        retaining { platform in
            if !self.quickSnapshotAvailable() {
                self.isBusy = false
                self.fail("no quick-resume snapshot; use Quick Save first")
                return
            }
            do { try self.validateSnapshotMetadata(self.quickSnapshotName) } catch {
                self.isBusy = false
                self.fail(error.localizedDescription)
                return
            }
            self.stopSync(platform, graceful: false)
            self.pendingResume = self.quickSnapshotName
            self.startSync(platform)
        }
    }

    // MARK: - Named snapshots

    package func saveSnapshot(_ name: String) throws {
        let clean = try sanitize(name)
        guard let qmp else { throw SocketError(message: "not running") }
        let out = try qmp.hmp("savevm \(clean)")
        if out.lowercased().contains("error") { throw SocketError(message: out) }
        try writeSnapshotMetadata(clean)
        log("savevm \(clean): \(out)")
    }

    package func restoreSnapshot(_ name: String) throws {
        let clean = try sanitize(name)
        guard let qmp else { throw SocketError(message: "not running") }
        try validateSnapshotMetadata(clean)
        let out = try qmp.hmp("loadvm \(clean)")
        if out.lowercased().contains("error") { throw SocketError(message: out) }
        log("loadvm \(clean): \(out)")
        retaining { $0.guestWasReplaced() }
    }

    package func listSnapshots() throws -> String {
        guard let qmp else { throw SocketError(message: "not running") }
        return try qmp.hmp("info snapshots")
    }

    private func sanitize(_ s: String) throws -> String {
        guard s.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil else {
            throw SocketError(message: "Snapshot names must contain 1–64 ASCII letters, digits, hyphens or underscores.")
        }
        return s
    }

    private func metadataURL(_ name: String) throws -> (MachinePlatform, URL) {
        let name = try sanitize(name)
        guard let platform else { throw SocketError(message: "not running") }
        return (platform, platform.snapshotMetadataURL(name))
    }

    private func writeSnapshotMetadata(_ name: String) throws {
        let (platform, url) = try metadataURL(name)
        let metadata = try platform.snapshotEnvironment()
        let data = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Refuse a snapshot whose emulator, disk or profile has changed since it was saved.
    package func validateSnapshotMetadata(_ name: String) throws {
        let (platform, url) = try metadataURL(name)
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            throw SocketError(message: "Snapshot compatibility metadata is missing. Cold start this device and save a new snapshot.")
        }
        let current = try platform.snapshotEnvironment()
        let changed = current.keys.filter { saved[$0] != current[$0] }.sorted()
        guard changed.isEmpty else {
            let names = changed.joined(separator: ", ")
            // An updated app or another QEMU cannot restore the state, but the
            // device itself starts as usual.
            if changed.contains("qemu_binary") || changed.contains("qemu_sha256") {
                throw SocketError(message: "This state was saved with a different emulator (\(names)), so it cannot be restored. Press Start to boot the device normally, then save a new state.")
            }
            throw SocketError(message: "Snapshot is incompatible (\(names)). Cold start and save a new snapshot.")
        }
    }

    // MARK: - RFBDelegate

    package func rfb(didConnect name: String) {
        status("VNC: \(name)")
    }

    package func rfb(didChangeSize width: Int, height: Int) {
        frameSize = CGSize(width: width, height: height)
        status("display \(width)x\(height)")
    }

    package func rfb(didUpdateFrame image: CGImage, width: Int, height: Int) {
        platform?.machine(frame: image, width: width, height: height)
    }

    package func rfb(didFail message: String) {
        platform?.machine(failed: message)
    }
}
