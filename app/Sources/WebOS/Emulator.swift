// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers
import CryptoKit
#if SWIFT_PACKAGE
import EmulatorCore
#endif

package protocol EmulatorDelegate: AnyObject {
    func emulator(_ e: Emulator, status: String)
    func emulator(_ e: Emulator, log: String)
    func emulator(_ e: Emulator, frame: CGImage, width: Int, height: Int)
    func emulator(_ e: Emulator, failed: String)
    func emulator(_ e: Emulator, bootedIn seconds: Double)
}

/// Settings that shape the machine QEMU is started with.
package struct GuestOptions {
    /// SSH on 127.0.0.1.
    package var hostForwards: Bool
    /// The developer services (Luna bus, debugger, inspector, HTTP) on 127.0.0.1.
    package var debugForwards: Bool
    package var developerShell: Bool
    package var offline: Bool
    package init(hostForwards: Bool = false, developerShell: Bool = false, offline: Bool = false, debugForwards: Bool = false) {
        self.hostForwards = hostForwards
        self.debugForwards = debugForwards
        self.developerShell = developerShell
        self.offline = offline
    }
}

/// A webOS guest: its launch configuration, touch channel, developer shell and
/// readiness rule. The process, control and display channels and snapshots are the
/// shared `MachineSession`'s.
package final class Emulator: MachinePlatform {
    package weak var delegate: EmulatorDelegate?

    package let root: URL
    package private(set) var version: String
    package private(set) var paths: ProjectPaths
    private let session: MachineSession

    @Locked private var touch: TouchClient? = nil  // the interface asks whether it is open
    private var touchHeartbeat: DispatchSourceTimer?
    /// Moves on whenever the touch channel is given up, so that a delayed attempt
    /// to open the old one does nothing.
    private var touchGeneration = 0
    private var readiness = ReadinessRule()

    package var useTouchOverlay = true
    package var hostForwards = false
    package var debugForwards = false
    package var developerShellEnabled = false
    package var offlineMode = false
    /// Off where standard output carries a machine-readable report.
    package var echoesLog: Bool {
        get { session.echoesLog }
        set { session.echoesLog = newValue }
    }
    package var audioBackend = "coreaudio"

    package init(root: URL, version: String) throws {
        self.root = root
        self.version = version
        self.paths = try ConfigLoader.paths(root: root, version: version)
        session = MachineSession(frameSize: CGSize(width: paths.profile.screen.width, height: paths.profile.screen.height),
                                 queueLabel: "webos.emulator")
        session.platform = self
        umask(0o077)
    }

    /// The machine the command-line self-test boots.
    package static func forSelfTest(root: URL, version: String) throws -> Emulator {
        let emulator = try Emulator(root: root, version: version)
        emulator.useTouchOverlay = true
        emulator.audioBackend = "none"
        // A test boot has no reason to reach the internet. Touch still works.
        emulator.offlineMode = true
        return emulator
    }

    // MARK: - Session

    package var running: Bool { session.running }
    package var isBusy: Bool { session.isBusy }
    package var booted: Bool { session.booted }
    package var frameSize: CGSize { session.frameSize }
    package var contentRatio: Double { session.contentRatio }
    package var quickSnapshotName: String { session.quickSnapshotName }

    package func start() { start(resume: nil) }
    package func start(resume: String?) { session.start(resume: resume) }
    package func stop(completion: (() -> Void)? = nil) { session.stop(completion: completion) }
    package func reset() { session.reset() }
    package func sendKeys(_ codes: [String]) { session.sendKeys(codes) }
    package func screenshot(to url: URL) throws { try session.screenshot(to: url) }
    package func saveQuickState(completion: @escaping (Result<Void, Error>) -> Void) { session.saveQuickState(completion: completion) }
    package func quickSnapshotAvailable() -> Bool { session.quickSnapshotAvailable() }
    package func quickResume() { session.quickResume() }
    package func saveSnapshot(_ name: String) throws { try session.saveSnapshot(name) }
    package func restoreSnapshot(_ name: String) throws { try session.restoreSnapshot(name) }
    package func listSnapshots() throws -> String { try session.listSnapshots() }

    package func apply(_ options: GuestOptions) {
        hostForwards = options.hostForwards
        debugForwards = options.debugForwards
        developerShellEnabled = options.developerShell
        offlineMode = options.offline
    }

    /// Restarts with the settings as they are now, not as they were at start.
    package func restart(with options: GuestOptions) {
        session.restart { self.apply(options) }
    }

    // MARK: - MachinePlatform

    package var site: MachineSite {
        MachineSite(label: version, state: paths.state, logs: paths.logs, log: paths.log, pidFile: paths.pidFile,
                    busyMessage: ProjectPaths.busyMessage, controlSocket: paths.qmp,
                    displaySocket: paths.qmp.deletingPathExtension().appendingPathExtension("rfb"),
                    forwardSockets: [paths.touchSocket, paths.shellSocket, paths.packageSocket])
    }

    private var activeDisk: URL { (useTouchOverlay && fileExists(paths.devDisk)) ? paths.devDisk : paths.disk }
    package var snapshotDisk: URL { activeDisk }
    package func imageTool() -> String? { RuntimeDependencies.executable("qemu-img") }
    package var toolEnvironment: [String: String] { RuntimeDependencies.environment }

    package func checkImages() throws {
        try RuntimeDependencies.requireIntact()
        guard fileExists(paths.vgaROM) else {
            throw SocketError(message: "missing VGA ROM; run scripts/build-vgabios.sh")
        }
        guard fileExists(paths.bootISO) else {
            throw SocketError(message: "missing boot ISO; run ./webos setup \(version)")
        }
        if !fileExists(paths.disk) && !fileExists(paths.devDisk) {
            throw SocketError(message: "missing disk; run ./webos setup \(version)")
        }
    }

    package func prepareDisks(resume: String?) throws {
        if useTouchOverlay && overlayNeedsBuild() && resume == nil {
            try buildOverlay()
        }
    }

    package func launchCommand(resume: String?) throws -> LaunchCommand {
        let disk = activeDisk
        guard fileExists(disk) else {
            throw SocketError(message: "missing disk \(disk.path); run ./webos setup \(version)")
        }
        var netParts = ["user", "id=net0"]
        if offlineMode {
            netParts.append("restrict=on")
        }
        // Neither guest service asks who is connecting, so both are reachable only
        // through sockets in this user's private runtime folder, never over TCP.
        if useTouchOverlay {
            // WTP is pointer records only and is required for interaction.
            netParts.append("hostfwd=unix:\(qemuOptionValue(paths.touchSocket.path))-:2324")
        }
        if useTouchOverlay && developerShellEnabled {
            // A root shell is privileged; never expose it unless explicitly enabled.
            netParts.append("hostfwd=unix:\(qemuOptionValue(paths.shellSocket.path))-:2323")
            // The one host service the guest can reach, even with its network
            // blocked: whatever is waiting on the package socket during an install.
            netParts.append("guestfwd=tcp:\(PackageHTTPServer.guestAddress):80-cmd:/usr/bin/nc -U "
                            + qemuOptionValue(paths.packageSocket.path))
        }
        // Ordinary TCP ports on this Mac's loopback: every account here, and a web page
        // in a browser, can try them. SSH and the developer services are separate choices.
        let forwards = (hostForwards ? paths.profile.sshForwards : [:])
            .merging(debugForwards ? paths.profile.debugForwards : [:]) { first, _ in first }
        netParts += forwards.map { "hostfwd=tcp:127.0.0.1:\($0.key)-:\($0.value)" }
        let net = netParts.joined(separator: ",")

        if let resume { try session.validateSnapshotMetadata(resume) }
        var args: [String] = [
            // QEMU would otherwise read a configuration file from beside itself.
            "-no-user-config",
            "-name", "webos-\(version)",
            "-M", paths.profile.qemu.machine,
            "-cpu", paths.profile.qemu.cpu,
            "-m", String(paths.profile.qemu.memory_mb),
            "-smp", String(paths.profile.qemu.smp),
            "-rtc", "base=localtime",
            "-drive", "file=\(qemuOptionValue(disk.path)),if=ide,format=qcow2,index=0,cache=writeback",
            "-drive", "file=\(qemuOptionValue(paths.bootISO.path)),media=cdrom,format=raw,index=2",
            "-boot", "order=\(paths.profile.qemu.boot_order)",
            "-vga", "std",
            "-global", "driver=VGA,property=romfile,value=\(qemuOptionValue(paths.vgaROM.path))",
        ]
        if let firmware = RuntimeDependencies.firmwareDirectory { args += ["-L", firmware.path] }
        if paths.profile.qemu.usb_tablet != false {
            args += ["-usb", "-device", "usb-tablet,id=webos-tablet"]
        }
        args += [
            "-audiodev", "\(audioBackend),id=snd0",
            "-device", "\(paths.profile.qemu.audio),audiodev=snd0",
            "-netdev", net,
            "-device", "\(paths.profile.qemu.nic),netdev=net0",
            "-qmp", "unix:\(paths.qmp.path),server,nowait",
            "-pidfile", paths.pidFile.path,
            "-display", "none",
            "-vnc", "unix:\(paths.qmp.deletingPathExtension().appendingPathExtension("rfb").path)",
        ]
        if audioBackend == "none" {
            // -audiodev none still needs the device to be valid; no extra flag
        }
        if let resume {
            // Restore the qcow2 VM state at startup.  This is a warm resume,
            // not a faster cold boot; status/log make that distinction.
            args += ["-loadvm", resume]
        }
        guard let exe = RuntimeDependencies.executable("qemu-system-i386") else {
            throw SocketError(message: "qemu-system-i386 was not found. Open Dependencies to choose its folder.")
        }
        return LaunchCommand(executable: exe, arguments: args, environment: RuntimeDependencies.environment)
    }

    package func displayConnected() {
        readiness = ReadinessRule(bootFloor: useTouchOverlay ? 35 : 40)
        connectTouch(attempt: 0)
    }

    package func machineWillStop() {
        touchGeneration += 1
        touchHeartbeat?.cancel(); touchHeartbeat = nil
        touch?.close(); touch = nil
    }

    package func guestWasReplaced() { reconnectTouch(after: 1.5) }

    /// webOS ignores the power button. Its kernel instead takes two keyboard
    /// requests (Alt+SysRq): write everything out, then make the disk read-only.
    package var flushSteps: [FlushStep] {
        [FlushStep(keys: ["alt", "sysrq", "s"], atLeast: 1, quiet: 1, atMost: 5),
         FlushStep(keys: ["alt", "sysrq", "u"], atLeast: 2, quiet: 1.5, atMost: 10)]
    }

    package func guestIsReady(paintedShare ratio: Double, elapsed: TimeInterval, resumed: Bool) -> Bool {
        let painted = readiness.add(paintedShare: ratio, elapsed: elapsed, resumed: resumed)
        guard useTouchOverlay else { return painted }
        guard painted, touch != nil,
              Int(frameSize.width) == paths.profile.screen.width,
              Int(frameSize.height) == paths.profile.screen.height else { return false }
        // When the optional shell is enabled it gives an extra readiness signal.
        return !developerShellEnabled
            || (try? GuestShell.run("echo __ready__", socket: paths.shellSocket, timeout: 1)) != nil
    }

    package func snapshotMetadataURL(_ name: String) -> URL {
        paths.state.appendingPathComponent("webos\(paths.tag)-\(name)-native.json")
    }

    package func snapshotEnvironment() throws -> [String: String] {
        guard let executable = RuntimeDependencies.executable("qemu-system-i386") else {
            throw SocketError(message: "QEMU is missing; cannot verify snapshot compatibility")
        }
        let binary = URL(fileURLWithPath: executable).resolvingSymlinksInPath()
        let disk = activeDisk
        let attrs = try FileManager.default.attributesOfItem(atPath: disk.path)
        let configData = try Data(contentsOf: root.appendingPathComponent("configs/versions.json"))
        let config = try JSONSerialization.jsonObject(with: configData) as? [String: Any]
        let versions = config?["versions"] as? [String: Any]
        guard let profile = versions?[version] as? [String: Any],
              let qemuProfile = profile["qemu"], let screenProfile = profile["screen"] else {
            throw SocketError(message: "Missing snapshot profile")
        }
        let signature = try JSONSerialization.data(withJSONObject: ["qemu": qemuProfile, "screen": screenProfile], options: .sortedKeys)
        func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        let stampURL = URL(fileURLWithPath: paths.devDisk.path + ".buildstamp")
        return [
            "schema": "1", "version": version,
            "disk": disk.resolvingSymlinksInPath().path,
            "disk_inode": String(describing: attrs[.systemFileNumber] ?? "unknown"),
            "disk_volume": String(describing: attrs[.systemNumber] ?? "unknown"),
            "qemu_binary": RuntimeDependencies.snapshotBinaryName(binary, bundled: RuntimeDependencies.bundledTools),
            "qemu_sha256": hash(try Data(contentsOf: binary, options: .mappedIfSafe)),
            "profile_sha256": hash(signature),
            "rom_sha256": hash(try Data(contentsOf: paths.vgaROM)),
            "overlay_stamp": hash((try? Data(contentsOf: stampURL)) ?? Data()),
            "audio_backend": audioBackend,
        ]
    }

    package func machine(status: String) { delegate?.emulator(self, status: status) }
    package func machine(log: String) { delegate?.emulator(self, log: log) }
    package func machine(frame: CGImage, width: Int, height: Int) { delegate?.emulator(self, frame: frame, width: width, height: height) }
    package func machine(failed: String) { delegate?.emulator(self, failed: failed) }
    package func machine(bootedIn seconds: Double) { delegate?.emulator(self, bootedIn: seconds) }

    // MARK: - Disks and tools

    private func overlayNeedsBuild() -> Bool {
        // This is persistent user storage. A new build may change compatibility,
        // but must never silently replace a device or discard its snapshots/apps.
        !fileExists(paths.devDisk)
    }

    private func buildOverlay() throws {
        session.status("preparing touch overlay (first run, ~1 min)…")
        session.log("building \(paths.devDisk.lastPathComponent)\n")
        let script = root.appendingPathComponent("scripts/make-devshell-image.sh")
        guard fileExists(script) else { throw SocketError(message: "missing scripts/make-devshell-image.sh") }
        let p = Process()
        p.executableURL = script
        p.arguments = [paths.devDisk.path]
        var env = RuntimeDependencies.environment
        env["WEBOS_VERSION"] = version
        p.environment = env
        let fh = try FileHandle(forWritingTo: paths.log)
        p.standardOutput = fh
        p.standardError = fh
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0, fileExists(paths.devDisk) else {
            throw SocketError(message: "touch overlay build failed; see \(paths.log.path)")
        }
    }

    private func qemuOptionValue(_ value: String) -> String { value.replacingOccurrences(of: ",", with: ",,") }

    // MARK: - Touch transport

    private func reconnectTouch(after delay: TimeInterval = 1.0) {
        touchHeartbeat?.cancel(); touchHeartbeat = nil
        touch?.close()
        touch = nil
        touchGeneration += 1
        let generation = touchGeneration
        session.queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.session.running, generation == self.touchGeneration else { return }
            self.connectTouch(attempt: 0)
        }
    }

    private func connectTouch(attempt: Int) {
        guard session.running else { return }
        let generation = touchGeneration
        do {
            let client = try TouchClient(path: paths.touchSocket.path, timeout: 1)
            guard client.width == paths.profile.screen.width, client.height == paths.profile.screen.height else {
                client.close()
                throw SocketError(message: "touch geometry does not match selected device")
            }
            touch = client
            startTouchHeartbeat()
            session.status("touch transport ready")
        } catch {
            if attempt < 180 && session.running {
                session.queue.asyncAfter(deadline: .now() + 1.0) {
                    guard generation == self.touchGeneration else { return }
                    self.connectTouch(attempt: attempt + 1)
                }
            } else {
                session.log("touch socket never appeared; input disabled\n")
            }
        }
    }

    private func startTouchHeartbeat() {
        touchHeartbeat?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: session.queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self, self.session.running, let client = self.touch else { return }
            do { try client.ping() } catch {
                self.session.log("touch heartbeat lost: \(error.localizedDescription); reconnecting, gesture cancelled\n")
                self.session.status("touch connection lost; reconnecting…")
                self.reconnectTouch(after: 0.1)
            }
        }
        touchHeartbeat = timer
        timer.resume()
    }

    // MARK: - Input

    private func performTouch(_ description: String, _ action: @escaping (TouchClient) throws -> Void) {
        // Network I/O never blocks AppKit. Failed records are deliberately not
        // replayed: a stale down/move must not create a phantom held gesture.
        session.queue.async {
            guard self.session.running, let client = self.touch else {
                if description.hasPrefix("down") { self.session.log("input ignored (transport not ready): \(description)\n") }
                return
            }
            if ProcessInfo.processInfo.environment["WEBOS_INPUT_TRACE"] == "1" { self.session.log("INPUT \(description)\n") }
            do { try action(client) } catch {
                self.session.log("touch disconnected during \(description), profile \(self.paths.profile.screen.width)x\(self.paths.profile.screen.height), framebuffer \(Int(self.frameSize.width))x\(Int(self.frameSize.height)): \(error.localizedDescription); reconnecting, gesture cancelled\n")
                self.session.status("touch connection lost; reconnecting…")
                self.reconnectTouch(after: 0.1)
            }
        }
    }

    package func touchDown(x: Int, y: Int) { performTouch("down(\(x),\(y))") { try $0.down(x: x, y: y) } }
    package func touchMove(x: Int, y: Int) { performTouch("move(\(x),\(y))") { try $0.move(x: x, y: y) } }
    package func touchUp() { performTouch("up") { try $0.up() } }

    package var touchReady: Bool { touch != nil }

    // MARK: - Guest console / IPK

    @discardableResult
    package func runConsole(_ command: String) throws -> String {
        guard developerShellEnabled else {
            throw SocketError(message: "Developer shell is disabled. Turn it on in Advanced and restart the device.")
        }
        let out = try GuestShell.run(command, socket: paths.shellSocket)
        session.log("$ \(command)\n\(out)\n")
        return out
    }

    package func installIPK(at url: URL, completion: @escaping (Result<String, Error>) -> Void) {
        session.queue.async { [weak self] in
            guard let self else { return }
            guard self.developerShellEnabled else {
                DispatchQueue.main.async {
                    completion(.failure(SocketError(message: "IPK installation requires the optional developer shell. Turn it on in Advanced and restart the device.")))
                }
                return
            }
            let name = url.lastPathComponent
            let server: PackageHTTPServer
            do { server = try PackageHTTPServer(file: url, socket: self.paths.packageSocket) } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            defer { server.stop() }
            let cmd = "cd /tmp && rm -f app.ipk && wget -O app.ipk 'http://\(PackageHTTPServer.guestAddress)/\(server.token)/package.ipk' && ipkg install /tmp/app.ipk && luna-send -n 1 palm://com.palm.applicationManager/rescan '{}'"
            do {
                let out = try GuestShell.run(cmd, socket: self.paths.shellSocket, timeout: 90)
                self.session.log("ipk install \(name):\n\(out)\n")
                DispatchQueue.main.async { completion(.success(out)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
}
