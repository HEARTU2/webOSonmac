// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
// Drives the app's device code against a real guest on a disposable device.
// tests/live/run.sh builds it and prepares the device.
// usage: webos-live <version> <package.ipk> <evidence folder>   (WEBOS_DATA_ROOT set)
import AppKit
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
let version = arguments[1], package = URL(fileURLWithPath: arguments[2])
let evidence = URL(fileURLWithPath: arguments[3])
let began = Date()
func say(_ text: String) { print(String(format: "%7.1f %@ %@", Date().timeIntervalSince(began), version, text)) }
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if !ok { failures += 1 }
    say("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " [\(detail)]")")
}
func pump(_ seconds: Double) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
}
@discardableResult func wait(_ timeout: Double, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !condition() && Date() < end { pump(0.1) }
    return condition()
}

final class Watcher: EmulatorDelegate {
    var boots = 0, errors: [String] = [], last = Data()
    func emulator(_ e: Emulator, status: String) {
        if !status.hasPrefix("booting") && !status.hasPrefix("restoring") { say("status \(status)") }
    }
    func emulator(_ e: Emulator, log: String) {
        for line in log.split(separator: "\n") where line.contains("warning") || line.contains("guest saved") || line.contains("heartbeat") { say("log \(line)") }
    }
    func emulator(_ e: Emulator, frame: CGImage, width: Int, height: Int) {
        if let data = frame.dataProvider?.data { last = data as Data }
    }
    func emulator(_ e: Emulator, failed: String) { errors.append(failed); say("failed \(failed)") }
    func emulator(_ e: Emulator, bootedIn seconds: Double) { boots += 1 }
}

// With --bundled the run proves nothing if a tool comes from anywhere else.
if ProcessInfo.processInfo.environment["WEBOS_LIVE_BUNDLED"] == "1" {
    let carried = RuntimeDependencies.bundledTools.map { $0.path + "/" } ?? "no carried tools/"
    let used = RuntimeDependencies.toolNames.map { RuntimeDependencies.executable($0) ?? "\($0) is missing" }
        + [RuntimeDependencies.firmwareDirectory?.path ?? "the firmware is missing"]
    say("tools \(used.joined(separator: " "))")
    if let problem = RuntimeDependencies.problem ?? used.first(where: { !$0.hasPrefix(carried) }) {
        say("FAIL the carried tools are not the ones in use: \(problem)")
        exit(1)
    }
}

let library = DeviceLibrary()
try library.initialize()
guard let device = try library.records().first(where: { $0.version == version }) else { fatalError("no device") }
let paths = try library.paths(device)
let emulator = try Emulator(root: library.location(device.id), version: version)
let watcher = Watcher()
emulator.delegate = watcher
emulator.echoesLog = false
emulator.audioBackend = "none"
emulator.apply(GuestOptions(developerShell: true, offline: true))

func console(_ command: String) -> String {
    do { return try emulator.runConsole(command) } catch { return "ERROR \(error.localizedDescription)" }
}
func run(_ tool: String, _ args: [String]) -> String {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.standardOutput = pipe; p.standardError = pipe
    try! p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}
/// A web server on this computer's own address, 127.0.0.1. A guest whose network
/// is open reaches it at 10.0.2.2; one whose network is blocked must not.
final class HostServer {
    @Locked private(set) var connections = 0
    private(set) var port: UInt16 = 0

    init(reply: String) throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listening = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, length) == 0 && listen(listener, 8) == 0
                    && getsockname(listener, $0, &length) == 0
            }
        }
        guard listening else { throw errnoMessage("host server") }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread {
            while true {
                let fd = accept(listener, nil, nil)
                if fd < 0 { return }
                self.connections += 1
                let client = Socket(fd: fd)
                client.setTimeouts(5)
                _ = try? client.readAvailable(4096)
                try? client.writeAll(Data("HTTP/1.0 200 OK\r\nContent-Length: \(reply.utf8.count)\r\nConnection: close\r\n\r\n\(reply)".utf8))
                client.close()
            }
        }
    }
}
/// Has the guest download an address, giving up after a while: the wget of webOS
/// 1.4.5 has no time limit of its own. Says how wget ended and what it saved.
func download(_ url: String) -> String {
    console("rm -f /tmp/probe; wget -q -O /tmp/probe '\(url)' 2>&1 & p=$!; (sleep 8; kill $p) >/dev/null 2>&1 & w=$!; wait $p; echo wget=$?; kill $w 2>/dev/null; cat /tmp/probe 2>/dev/null; echo")
        .replacingOccurrences(of: "\n", with: " ")
}
func shot(_ name: String) { try? emulator.screenshot(to: evidence.appendingPathComponent("\(version)-\(name).png")) }
func shellAnswers() -> Bool { console("echo alive").contains("alive") }
func boot(_ label: String, start: () -> Void) {
    let count = watcher.boots, from = Date()
    start()
    let ok = wait(220) { watcher.boots > count && emulator.touchReady }
    check("\(label): ready", ok, String(format: "%.1f s, painted %.2f", Date().timeIntervalSince(from), emulator.contentRatio))
    if !ok { shot("not-ready"); emulator.stop(); pump(20); exit(1) }
    check("\(label): home screen showing when ready", emulator.contentRatio >= 0.5, String(format: "%.3f", emulator.contentRatio))
    check("\(label): shell answers", wait(60, shellAnswers))
}
func stop(_ label: String) {
    var done = false
    let from = Date()
    emulator.stop { done = true }
    check("\(label): stopped", wait(40) { done } && !emulator.running, String(format: "%.1f s", Date().timeIntervalSince(from)))
}
let appID = "io.github.heartu2.hellowebos"
func installed() -> Bool { console("ipkg list_installed | grep \(appID); ls /media/cryptofs/apps/usr/palm/applications/").contains(appID) }

boot("cold boot") { emulator.start() }
shot("1-ready")
let pid = (try? String(contentsOf: paths.pidFile))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
let listening = run("/usr/sbin/lsof", ["-nP", "-a", "-p", pid, "-iTCP", "-sTCP:LISTEN"])
check("no TCP port is listening", !pid.isEmpty && listening.isEmpty, listening)
for socket in [paths.qmp, paths.touchSocket, paths.shellSocket] {
    let mode = (try? FileManager.default.attributesOfItem(atPath: socket.path))?[.posixPermissions] as? NSNumber
    check("\(socket.pathExtension) socket is private", mode.map { $0.intValue & 0o077 == 0 } ?? false, String(mode?.intValue ?? -1, radix: 8))
}
let folder = (try? FileManager.default.attributesOfItem(atPath: paths.ipcDirectory.path))?[.posixPermissions] as? NSNumber
check("runtime folder is private", folder?.intValue == 0o700)
// "Blocked" means something only if the same download works where it should: from
// the one address left open, which the app serves packages from.
let reply = "reply-\(UUID().uuidString)"
let replyFile = evidence.appendingPathComponent("\(version)-network-reply.txt")
try reply.write(to: replyFile, atomically: true, encoding: .utf8)
let openAddress = try PackageHTTPServer(file: replyFile, socket: paths.packageSocket)
let allowed = download("http://\(PackageHTTPServer.guestAddress)/\(openAddress.token)/package.ipk")
openAddress.stop()
check("guest downloads from the address left open to it", allowed.contains("wget=0") && allowed.contains(reply), allowed)
let host = try HostServer(reply: reply)
let own = run("/usr/bin/curl", ["-s", "-m", "5", "http://127.0.0.1:\(host.port)/"])
let reached = host.connections  // curl's, which shows the server answers
let blocked = download("http://10.0.2.2:\(host.port)/")
let kept = own == reply && reached == 1 && host.connections == reached
let failed = blocked.contains("wget=") && !blocked.contains("wget=0") && !blocked.contains(reply)
check("guest network is blocked", kept && failed,
      "\(host.connections - reached) connections from the guest; \(blocked)")

var result: Result<String, Error>?
let from = Date()
emulator.installIPK(at: package) { result = $0 }
wait(120) { result != nil }
if case .success(let out)? = result { check("package installs with the network blocked", true, String(format: "%.1f s %@", Date().timeIntervalSince(from), String(out.suffix(80)).replacingOccurrences(of: "\n", with: " "))) }
else { check("package installs with the network blocked", false, String(describing: result)) }
check("installed app is listed", wait(20, installed))
_ = console("luna-send -n 1 palm://com.palm.applicationManager/launch '{\"id\":\"\(appID)\"}'")
pump(8); shot("2-app")

let marker = console("dd if=/dev/urandom of=/var/live-marker bs=64k count=64 2>/dev/null; md5sum /var/live-marker").split(separator: " ").first { $0.count >= 32 }.map { String($0.suffix(32)) } ?? "none"
check("marker written", marker.count == 32, marker)
stop("stop right after writing")
boot("second boot") { emulator.start() }
check("data written just before the stop survives", console("md5sum /var/live-marker").contains(marker))
check("installed app survives", installed())

var saved: Result<Void, Error>?
emulator.saveQuickState { saved = $0 }
wait(90) { saved != nil }
if case .success? = saved { check("quick save", true) } else { check("quick save", false, String(describing: saved)) }
_ = console("echo x > /var/after-save; sync")
boot("quick resume") { emulator.quickResume() }
check("resume restores the saved state", console("ls /var/after-save 2>&1").contains("No such file"))
pump(3)
let before = watcher.last
let width = Int(emulator.frameSize.width), height = Int(emulator.frameSize.height)
let x = version == "3.0.5" ? Int(Double(width) * 0.95) : Int(Double(width) * 0.89)
let y = version == "1.4.5" ? 418 : Int(Double(height) * 0.93)
shot("3-before-tap")
emulator.touchDown(x: x, y: y); pump(0.15); emulator.touchUp(); pump(3)
shot("4-after-tap")
let changed = zip(before, watcher.last).filter { $0 != $1 }.count
check("tap changes the display", Double(changed) / Double(max(1, before.count)) > 0.01, "\(changed) bytes")

do {
    try emulator.saveSnapshot("live1")
    _ = console("echo y > /var/after-named; sync")
    let listed = try emulator.listSnapshots()
    try emulator.restoreSnapshot("live1")
    pump(6)
    check("named snapshot saves, lists and restores", listed.contains("live1") && wait(60, shellAnswers) && console("ls /var/after-named 2>&1").contains("No such file"))
    check("touch reconnects after restore", wait(30) { emulator.touchReady })
} catch { check("named snapshot", false, error.localizedDescription) }

_ = console("echo reset-marker > /var/reset-marker")
emulator.reset()
pump(25)
check("guest returns after reset", wait(200) { emulator.touchReady && shellAnswers() })
check("data written just before the reset survives", console("cat /var/reset-marker").contains("reset-marker"))
pump(20); shot("5-after-reset")
boot("restart") { emulator.restart(with: GuestOptions(developerShell: true, offline: true)) }
stop("final stop")
check("sockets removed after stop", [paths.qmp, paths.touchSocket, paths.shellSocket, paths.packageSocket].allSatisfy { !fileExists($0) })
check("no unexpected errors", watcher.errors.isEmpty, watcher.errors.joined(separator: "; "))
say("RESULT \(failures == 0 ? "PASS" : "FAIL (\(failures))")")
exit(failures == 0 ? 0 : 1)
