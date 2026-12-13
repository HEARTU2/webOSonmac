// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation

final class FailureDelegate: RFBDelegate {
    var error: String?
    func rfb(didUpdateFrame image: CGImage, width: Int, height: Int) {}
    func rfb(didChangeSize width: Int, height: Int) {}
    func rfb(didFail message: String) { error = message }
    func rfb(didConnect name: String) {}
}

@main
struct NativeRegressions {
    static func main() throws {
        let args = CommandLine.arguments
        switch args[1] {
        case "ipc":
            let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: base) }
            try SecureIPC.prepare(base: base, namespace: "owned", device: "device")
            try SecureIPC.prepare(base: base, namespace: "owned", device: "device") // idempotent
            let privateChild = base.appendingPathComponent("owned/device")
            let attributes = try FileManager.default.attributesOfItem(atPath: privateChild.path)
            precondition((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
            func rejected(_ namespace: String, _ device: String) {
                do { try SecureIPC.prepare(base: base, namespace: namespace, device: device); fatalError("insecure IPC path accepted") }
                catch { }
            }
            try FileManager.default.createSymbolicLink(atPath: base.appendingPathComponent("link").path, withDestinationPath: base.appendingPathComponent("owned").path)
            rejected("link", "device")
            try FileManager.default.createSymbolicLink(atPath: base.appendingPathComponent("owned/link").path, withDestinationPath: privateChild.path)
            rejected("owned", "link")
            try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: base.appendingPathComponent("owned").path)
            try SecureIPC.prepare(base: base, namespace: "owned", device: "device")
            let namespaceAttributes = try FileManager.default.attributesOfItem(atPath: base.appendingPathComponent("owned").path)
            precondition((namespaceAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: privateChild.path)
            try SecureIPC.prepare(base: base, namespace: "owned", device: "device")
            let childAttributes = try FileManager.default.attributesOfItem(atPath: privateChild.path)
            precondition((childAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
            rejected("owned", "../escape")
        case "ipc-system-base":
            // The base the app really uses. /tmp is a system symlink on macOS, so a
            // temporary-directory fixture does not exercise it.
            let namespace = "classic-webos-test-\(UUID().uuidString)"
            let socket = URL(fileURLWithPath: "/tmp/\(namespace)", isDirectory: true)
                .appendingPathComponent("device", isDirectory: true).appendingPathComponent("webos.qmp")
            let device = socket.deletingLastPathComponent()
            let owned = device.deletingLastPathComponent()
            let alias = URL(fileURLWithPath: "/tmp/\(namespace)-alias")
            defer {
                try? FileManager.default.removeItem(at: owned)
                try? FileManager.default.removeItem(at: alias)
            }
            // Same derivations as MachineSession.startSync and DeviceStore.executionLease.
            try SecureIPC.prepare(base: owned.deletingLastPathComponent(), namespace: namespace, device: "device")
            try SecureIPC.prepare(base: URL(fileURLWithPath: "/tmp", isDirectory: true), namespace: namespace, device: "library")
            for directory in [owned, device, owned.appendingPathComponent("library")] {
                let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
                precondition((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
            }
            try VMExecutionLock(directory: owned).file.close()
            // Resolving the trusted base must not relax checks on anything below it.
            try FileManager.default.createSymbolicLink(atPath: owned.appendingPathComponent("link").path, withDestinationPath: device.path)
            try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: owned.path)
            for (parent, child) in [(namespace, "link"), (alias.lastPathComponent, "device")] {
                do {
                    try SecureIPC.prepare(base: URL(fileURLWithPath: "/tmp", isDirectory: true), namespace: parent, device: child)
                    fatalError("symlinked IPC directory accepted below /tmp")
                } catch { }
            }
        case "welcome":
            func decided(_ deviceCount: Int, _ welcomeSeen: Bool, _ tourOffered: Bool) -> Welcome {
                Welcome.decide(deviceCount: deviceCount, welcomeSeen: welcomeSeen, tourOffered: tourOffered)
            }
            precondition(decided(0, false, false) == .welcome, "a first launch shows the welcome screen")
            precondition(decided(0, false, true) == .welcome, "with no devices an earlier tour offer changes nothing")
            precondition(decided(2, false, false) == .offerTour, "an upgrader with devices is offered the tour")
            precondition(decided(2, false, true) == .nothing, "the tour is offered once")
            for tourOffered in [false, true] {
                precondition(decided(0, true, tourOffered) == .nothing, "a seen welcome stays away")
                precondition(decided(2, true, tourOffered) == .nothing, "a seen welcome offers no tour")
            }
            func open(_ stored: Bool?, _ developerShell: Bool) -> Bool {
                Welcome.advancedStartsOpen(stored: stored, developerShell: developerShell)
            }
            precondition(open(nil, true), "Advanced starts open with the developer shell on")
            precondition(open(true, false), "a stored open choice is kept")
            precondition(!open(nil, false), "Advanced starts closed")
            precondition(!open(false, true), "a stored closed choice beats the developer shell")
            // Stored on users' Macs: renaming one forgets what they chose.
            precondition([Welcome.seenKey, Welcome.tourOfferedKey, Welcome.advancedOpenKey]
                         == ["WelcomeSeen", "TourOffered", "AdvancedOpen"])
        case "keymap":
            func codes(_ keyCode: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) -> [String]? {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                             windowNumber: 0, context: nil, characters: characters,
                                             charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
                return KeyMap.codes(for: event)
            }
            // Every name the table can produce: special key codes, then printable ASCII.
            var names = Set<String>()
            for keyCode in UInt16(0)..<128 { names.formUnion(codes(keyCode, "") ?? []) }
            for value in 32..<127 {
                names.formUnion(codes(200, String(UnicodeScalar(UInt8(value))), [.control, .option, .shift]) ?? [])
            }
            print("QCODES " + names.sorted().joined(separator: " "))
            fflush(stdout)
            precondition(codes(49, " ") == ["spc"], "Space must send QEMU's spc")
            precondition(codes(49, " ", .shift) == ["shift", "spc"], "Shift-Space")
            precondition(codes(200, " ") == ["spc"], "space character without the Space key code")
        case "execution-lock":
            let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: base) }
            try SecureIPC.prepare(base: base, namespace: "owned", device: "device")
            let directory = base.appendingPathComponent("owned")
            let first = try VMExecutionLock(directory: directory)
            do { _ = try VMExecutionLock(directory: directory, busyMessage: "supplied by the platform"); fatalError("second VM lock was accepted") }
            catch { precondition(error.localizedDescription == "supplied by the platform") }
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            child.arguments = ["-c", "import os,sys,fcntl; assert os.fstat(0).st_ino == os.stat(sys.argv[1]).st_ino; fcntl.flock(0,fcntl.LOCK_EX|fcntl.LOCK_NB)", directory.appendingPathComponent("vm.lock").path]
            child.standardInput = first.file
            try child.run()
            child.waitUntilExit()
            precondition(child.terminationStatus == 0, "child did not inherit execution lock")
            try first.file.close()
            let next = try VMExecutionLock(directory: directory)
            try next.file.close()
            try FileManager.default.removeItem(at: directory.appendingPathComponent("vm.lock"))
            try FileManager.default.createSymbolicLink(atPath: directory.appendingPathComponent("vm.lock").path, withDestinationPath: "/dev/null")
            do { _ = try VMExecutionLock(directory: directory); fatalError("symlink execution lock accepted") }
            catch { }
        case "geometry":
            for size in [CGSize(width: 320, height: 480), CGSize(width: 480, height: 800), CGSize(width: 1024, height: 768)] {
                let view = DisplayView(frame: NSRect(x: 0, y: 0, width: 640, height: 800))
                view.deviceSize = size
                for framed in [false, true] {
                    view.showDeviceFrame = framed
                    for integer in [false, true] {
                        view.integerScaling = integer
                        guard let center = view.image(at: NSPoint(x: 320, y: 400)) else { fatalError("center excluded") }
                        precondition(abs(center.x - size.width / 2) < 0.001)
                        precondition(abs(center.y - size.height / 2) < 0.001)
                        for y in stride(from: 0.0, through: 800.0, by: 0.5) {
                            if let p = view.image(at: NSPoint(x: 320, y: y)) {
                                precondition(p.x >= 0 && p.x < size.width && p.y >= 0 && p.y < size.height)
                            }
                        }
                    }
                }
            }
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .shift], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 123)!
            precondition(KeyMap.codes(for: event) == ["ctrl", "shift", "left"])
        case "scroll":
            let view = DisplayView(frame: NSRect(x: 0, y: 0, width: 640, height: 800))
            view.deviceSize = CGSize(width: 320, height: 480)
            var events: [(String, Int, Int, TimeInterval)] = []
            view.onDown = { x, y in events.append(("down", x, y, ProcessInfo.processInfo.systemUptime)) }
            view.onMove = { x, y in events.append(("move", x, y, ProcessInfo.processInfo.systemUptime)) }
            view.onUp = { events.append(("up", 0, 0, ProcessInfo.processInfo.systemUptime)) }
            func pump(_ seconds: TimeInterval) {
                let end = Date().addingTimeInterval(seconds)
                while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
            }
            view.scroll(at: NSPoint(x: 320, y: 400), deltaX: 0, deltaY: -80, precise: true)
            precondition(events.count == 1 && events[0].0 == "down", "wheel must begin one gesture")
            pump(0.4)
            precondition(events.filter { $0.0 == "down" }.count == 1)
            precondition(events.filter { $0.0 == "up" }.count == 1)
            let moves = events.filter { $0.0 == "move" }
            precondition(moves.count >= 3 && moves.allSatisfy { $0.1 >= 0 && $0.1 < 320 && $0.2 >= 0 && $0.2 < 240 })
            for pair in zip(moves, moves.dropFirst()) {
                precondition(pair.1.3 - pair.0.3 >= 0.008, "wheel moves must be paced")
            }
            view.scroll(at: NSPoint(x: 320, y: 400), deltaX: 30, deltaY: 40, precise: false)
            view.viewWillMove(toWindow: nil) // closure/removal cancellation
            let count = events.count
            precondition(events.last?.0 == "up")
            pump(0.3)
            precondition(events.count == count, "cancelled wheel emitted a ghost event")
            view.cancelInput()
            precondition(events.count == count, "cancellation double-released")
        case "touch-ping":
            let touch = try TouchClient(path: args[2], timeout: 0.5)
            try touch.ping()
            do { try touch.ping(); fatalError("dead touch peer heartbeat accepted") }
            catch { print("EXPECTED heartbeat \(error.localizedDescription)") }
        case "touch-disconnect":
            let touch = try TouchClient(path: args[2], timeout: 0.5)
            precondition(touch.width == 320 && touch.height == 480)
            try touch.down(x: 99999, y: -200)
            do {
                try touch.move(x: 1, y: 1)
                fatalError("broken touch connection was swallowed")
            } catch { print("EXPECTED \(error.localizedDescription)") }
        case "qmp-error":
            let client = try QMPClient(path: args[2], timeout: 0.5)
            do {
                _ = try client.hmp("savevm test")
                fatalError("QMP/HMP failure reported success")
            } catch { print("EXPECTED \(error.localizedDescription)") }
        case "flush-settles", "flush-busy":
            let client = try QMPClient(path: args[2], timeout: 0.5)
            let steps = [FlushStep(keys: ["alt", "sysrq", "s"], atLeast: 0.1, quiet: 0.4, atMost: 3),
                         FlushStep(keys: ["alt", "sysrq", "u"], atLeast: 0.1, quiet: 0.4, atMost: 1.5)]
            let began = Date()
            let finished = GuestFlush.run(steps, control: client)
            let took = Date().timeIntervalSince(began)
            if args[1] == "flush-settles" {
                precondition(finished && took >= 1.8 && took < 4, "did not wait for writes to stop: \(took)")
            } else {
                precondition(!finished && took >= 4.4 && took < 7, "a guest that keeps writing must be bounded: \(took)")
            }
        case "rfb-size":
            let client = RFBClient()
            do {
                try client.connect(port: UInt16(args[2])!, timeout: 0.5)
                fatalError("invalid framebuffer was accepted")
            } catch { precondition(error.localizedDescription.contains("framebuffer")) }
        case "rfb-rect":
            let client = RFBClient(), delegate = FailureDelegate()
            client.delegate = delegate
            try client.connect(port: UInt16(args[2])!, timeout: 0.5)
            let deadline = Date().addingTimeInterval(2)
            while delegate.error == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(delegate.error?.contains("rectangle") == true, "invalid rectangle was not rejected")
            client.disconnect()
        case "download-events":
            func parsed(_ line: String) -> DownloadEvent? { DownloadEvent.parse(line) }
            precondition(parsed(#"{"event":"progress","version":"2.2.4","bytes":1048576,"total":228619776}"#) == .progress(version: "2.2.4", bytes: 1_048_576, total: 228_619_776))
            precondition(parsed(#"{"event": "retry", "version": "1.4.5", "attempt": 2}"#) == .retry(version: "1.4.5", attempt: 2))
            precondition(parsed(#"{"event":"done","version":"3.0.5","path":"/a b/c.ova"}"#) == .done(version: "3.0.5", path: "/a b/c.ova"))
            precondition(parsed(#"{"event":"error","version":"2.2.4","code":"space","message":"The disk is full."}"#) == .failed(version: "2.2.4", code: "space", message: "The disk is full."))
            // Nothing else is an event: noise, cut-off lines, unknown events, missing or mistyped fields.
            for noise in ["", "   ", "Traceback (most recent call last):", #"{"event":"progress","version":"2.2.4","bytes":5"#, "[]", "null",
                          #"{"event":"started","version":"2.2.4"}"#, #"{"version":"2.2.4","bytes":1,"total":2}"#, #"{"event":"progress","version":"2.2.4","bytes":1}"#,
                          #"{"event":"progress","version":"2.2.4","bytes":"1","total":2}"#, #"{"event":"progress","version":"2.2.4","bytes":true,"total":2}"#,
                          #"{"event":"progress","version":"2.2.4","bytes":1.5,"total":2}"#, #"{"event":"progress","version":7,"bytes":1,"total":2}"#,
                          #"{"event":"done","version":"2.2.4"}"#, #"{"event":"error","version":"2.2.4","code":"network"}"#, #"{"event":"retry","version":"2.2.4"}"#] {
                precondition(parsed(noise) == nil, "accepted: \(noise)")
            }
            // The fixed words of the dialogs.
            let items = [PlannedImage(version: "2.2.4", host: "github.com", size: 228_619_776), PlannedImage(version: "1.4.5", host: "app.box.com", size: 164_460_248)]
            precondition(DownloadCopy.consentTitle == "Download webOS images?")
            precondition(DownloadCopy.consentLine(items[0]) == "webOS 2.2.4: 229 MB from github.com")
            let text = DownloadCopy.consentText(items)
            precondition(text.hasPrefix("webOS 2.2.4: 229 MB from github.com\nwebOS 1.4.5: 164 MB from app.box.com\n"))
            precondition(text.contains("These are proprietary Palm/HP software hosted by third parties. Downloading them gives you no rights to them. Continue only if you are entitled to use them."))
            precondition(text.hasSuffix("Each file is checked against its expected SHA-256 before use."))
            precondition(DownloadCopy.deleteConfirm == "Delete downloaded webOS files? Your devices are not affected.")
            precondition(DownloadCopy.size(1_234_000_000) == "1.2 GB" && DownloadCopy.size(999_000) == "1 MB")
            precondition(DownloadCopy.progressText(.progress(version: "1.4.5", bytes: 82_000_000, total: 164_460_248), position: 2, count: 2) == "Image 2 of 2, webOS 1.4.5: 82 MB of 164 MB")
            precondition(DownloadCopy.progressText(.done(version: "1.4.5", path: ""), position: 1, count: 1) == nil)
            // One click: the fetches are exactly what the notice lists.
            func steps(_ planned: [String], needsPreparing: Bool) -> DownloadSteps {
                DownloadSteps.make(version: "1.4.5", dependency: "2.2.4", dependencyNeedsPreparing: needsPreparing,
                                   planned: planned.map { PlannedImage(version: $0, host: "h", size: 1) })
            }
            precondition(steps(["2.2.4", "1.4.5"], needsPreparing: true) == DownloadSteps(order: ["2.2.4", "1.4.5"], fetch: ["2.2.4", "1.4.5"]))
            // The file check says the boot image is missing, the plan says its archive is here: prepared, not fetched.
            precondition(steps(["1.4.5"], needsPreparing: true) == DownloadSteps(order: ["2.2.4", "1.4.5"], fetch: ["1.4.5"]))
            // The file check says it is ready, the plan lists the archive anyway: it is in the notice, so it is fetched.
            precondition(steps(["2.2.4", "1.4.5"], needsPreparing: false) == DownloadSteps(order: ["2.2.4", "1.4.5"], fetch: ["2.2.4", "1.4.5"]))
            precondition(steps([], needsPreparing: false) == DownloadSteps(order: ["1.4.5"], fetch: []))
            precondition(DownloadSteps.make(version: "2.2.4", dependency: nil, dependencyNeedsPreparing: true, planned: []) == DownloadSteps(order: ["2.2.4"], fetch: []))
        case "updates":
            try updateTests()
        case "update-fetch":
            // One request to a loopback server; the python peer checks what arrived and answers.
            // Usage: update-fetch KIND PORT
            try updateFetch(kind: args[2], port: args[3])
        case "http":
            let server = try PackageHTTPServer(file: URL(fileURLWithPath: args[2]), socket: URL(fileURLWithPath: args[3]))
            print(server.token)
            fflush(stdout)
            _ = readLine()
            server.stop()
        default: fatalError("unknown test")
        }
        print("PASS \(args[1])")
    }
}

// MARK: - Update check

private func releaseJSON(_ entries: [[String: Any]]) -> Data { try! JSONSerialization.data(withJSONObject: entries) }
private let releasesPage = "https://github.com/HEARTU2/webOSonmac/releases/tag/"
private func release(_ tag: Any, draft: Bool = false, pre: Bool = false, page: String? = nil) -> [String: Any] {
    var entry: [String: Any] = ["tag_name": tag, "draft": draft, "prerelease": pre, "name": "Release \(tag)"]
    entry["html_url"] = page ?? releasesPage + "\(tag)"
    return entry
}
private func notice(_ entries: [[String: Any]], running: String = "0.2.0", skipping: String? = nil) -> ReleaseNotice? {
    try! UpdateCheck.newest(in: releaseJSON(entries), running: AppVersion(running)!, skipping: skipping)
}
private func throwsError(_ reply: Data, running: String = "0.2.0") -> Bool {
    do { _ = try UpdateCheck.newest(in: reply, running: AppVersion(running)!, skipping: nil); return false } catch { return true }
}

/// Counts the requests a session makes without sending any of them.
final class CountingProtocol: URLProtocol {
    static var requests = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests += 1
        let body = Data("[]".utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func updateTests() throws {
    // Versions.
    func v(_ s: String) -> AppVersion { AppVersion(s)! }
    precondition(v("0.2.0") > v("0.1.0"))
    precondition(v("0.10.0") > v("0.9.0"), "compared as numbers, not as text")
    precondition(v("1.0.0") > v("0.99.99") && v("0.2.1") > v("0.2.0"))
    precondition(v("0.2.0-beta.1") < v("0.2.0"), "a suffix ranks below the plain version")
    precondition(v("0.2.0-beta.2") > v("0.2.0-beta.1") && v("0.2.0-beta.10") > v("0.2.0-beta.2") && v("0.2.0-rc.1") > v("0.2.0-beta.9"))
    precondition(v("0.2.0-beta") < v("0.2.0-beta.1"))
    precondition(v("0.2.0-rc.0") < v("0.2.0-rc.1") && v("0.2.0-0a") != v("0.2.0-0b"), "a lone 0 and a piece with letters are still versions")
    precondition(v("0.2.0-beta.1") > v("0.1.9"))
    precondition(v("v0.2.0") == v("0.2.0") && v("v0.2.0").description == "0.2.0")
    precondition(v("0.2.0-rc.1").description == "0.2.0-rc.1")
    for bad in ["latest", "", " ", "v", "0.2", "0.2.0.1", "a.b.c", "0.2.x", "0..1", "-0.2.0", "0.2.0-", "0.2.0-be ta", "V0.2.0", "vv0.2.0", "0.2.0+build",
                "99999999999999999999.0.0", "1.2.3 ", " 1.2.3", "1.-2.3", "+1.2.3", "１.２.３", "0.2.0-é", "0.2.0\n", "0.2.0-\u{0}", "0.2.0-rc.01", "0.2.0-00"] {
        precondition(AppVersion(bad) == nil, "accepted: \(bad.debugDescription)")
    }
    precondition(AppVersion(String(repeating: "9", count: 10) + ".0.0") == nil, "too many digits for a version number")
    precondition(AppVersion(String(repeating: "x", count: 100_000)) == nil)

    // Replies.
    let running = v("0.2.0")
    precondition(notice([release("v0.3.0-beta.1", pre: true)]) == ReleaseNotice(version: "0.3.0-beta.1", page: URL(string: releasesPage + "v0.3.0-beta.1")!))
    precondition(notice([release("v0.3.0")])?.version == "0.3.0")
    precondition(notice([release("v0.3.0", draft: true)]) == nil, "drafts are ignored")
    precondition(notice([release("v0.2.0")]) == nil, "the same version is not news")
    precondition(notice([release("v0.1.0")]) == nil && (notice([release("v0.2.0-beta.1", pre: true)])) == nil, "older is not news")
    precondition(notice([release("v0.3.0")], skipping: "0.3.0") == nil, "a skipped version stays quiet")
    precondition(notice([release("v0.3.0")], skipping: "v0.3.0") == nil, "however the skipped version was written")
    precondition(notice([release("v0.3.1"), release("v0.3.0")], skipping: "0.3.0")?.version == "0.3.1", "a newer one than the skipped one shows")
    precondition(notice([release("v0.3.0"), release("v0.3.1")], skipping: "0.3.1") == nil, "the newest is skipped: an older one is not offered instead")
    precondition(notice([release("v0.3.0")], skipping: "garbage")?.version == "0.3.0")
    precondition(notice([release("v0.1.0"), release("v0.3.0", draft: true), release("v0.2.5", pre: true), release("v0.10.0"), release("v0.9.0"), release("v0.2.0")])?.version == "0.10.0", "the highest wins")
    precondition(notice([]) == nil && (notice([release("v0.2.0")])) == nil, "an empty list or no news is not an error")
    // Entries that are not usable are skipped; the rest still count.
    let mixed: [Any] = [42, "text", NSNull(), [String: Any](), ["tag_name": 7, "html_url": releasesPage + "x"], ["tag_name": "latest", "html_url": releasesPage + "latest"],
                        ["tag_name": "v9.9.9"], ["html_url": releasesPage + "v9.9.9"], ["tag_name": "v0.4.0", "html_url": 3],
                        ["tag_name": "v0.3.0", "html_url": releasesPage + "v0.3.0", "draft": "yes"], release("v0.3.5", draft: true)]
    precondition(try! UpdateCheck.newest(in: JSONSerialization.data(withJSONObject: mixed), running: running, skipping: nil)?.version == "0.3.0")
    precondition(notice([release("v1.0.0", page: nil), release("../../etc", page: nil)])?.version == "1.0.0")
    // Pages that are not the project's.
    let evil = [
        "https://github.com.evil.example/HEARTU2/webOSonmac/releases/tag/v9.0.0",
        "https://evil.example/https://github.com/HEARTU2/webOSonmac/releases/tag/v9.0.0",
        "https://github.com@evil.example/HEARTU2/webOSonmac/releases/tag/v9.0.0",
        "https://user:pw@github.com/HEARTU2/webOSonmac/releases/tag/v9.0.0",
        "https://github.com:8443/HEARTU2/webOSonmac/releases/tag/v9.0.0",
        "http://github.com/HEARTU2/webOSonmac/releases/tag/v9.0.0",
        "javascript://github.com/HEARTU2/webOSonmac/releases/",
        "file:///HEARTU2/webOSonmac/releases/tag/v9.0.0",
        "https://GITHUB.com.evil.example/HEARTU2/webOSonmac/releases/tag/v9.0.0",
        "https://github.com./HEARTU2/webOSonmac/releases/tag/v9.0.0",
        "https://github.com/HEARTU2/webOSonmac/releases",
        "https://github.com/HEARTU2/webOSonmac/releases/",
        "https://github.com/HEARTU2/webOSonmac/releases/../../../evil/x",
        "https://github.com/HEARTU2/webOSonmac/releases/%2e%2e/%2e%2e/evil/x",
        "https://github.com/HEARTU2/webOSonmac-evil/releases/tag/v9.0.0",
        "https://github.com/HEARTU2/webOSonmac/releasesx/tag/v9.0.0",
        "https://github.com/heartu2/webosonmac/releases/tag/v9.0.0",
        "https://github.com/evil/webOSonmac/releases/tag/v9.0.0",
        "//github.com/HEARTU2/webOSonmac/releases/tag/v9.0.0",
        "/HEARTU2/webOSonmac/releases/tag/v9.0.0", "", "not a url",
    ]
    for page in evil {
        precondition(notice([release("v9.0.0", page: page)]) == nil, "accepted release page: \(page)")
        precondition(notice([release("v9.0.0", page: page), release("v0.3.0")])?.version == "0.3.0", "an entry with a foreign page hides the real ones: \(page)")
    }
    precondition(notice([release("v0.3.0", page: "https://github.com/HEARTU2/webOSonmac/releases/tag/v0.3.0?x=1#top")])?.version == "0.3.0")
    precondition(notice([release("v0.3.0", page: "https://github.com/HEARTU2/webOSonmac/releases/latest")])?.version == "0.3.0")
    // Replies that are not a list of releases.
    for reply in [#"{"message":"API rate limit exceeded for 203.0.113.1.","documentation_url":"https://docs.github.com"}"#, "<html><body>Sign in to your network</body></html>",
                  "", "   ", "null", "42", #""text""#, "[", #"[{"tag_name":"v9.0.0""#, "\u{0}\u{1}", "{}"] {
        precondition(throwsError(Data(reply.utf8)), "no error for \(reply.prefix(30))")
    }
    precondition(throwsError(Data([0xff, 0xfe, 0x00, 0x80])))
    let atLimit = Data(repeating: 0x20, count: UpdateCheck.maximumReply - 2) + Data("[]".utf8)
    precondition(try! UpdateCheck.newest(in: atLimit, running: running, skipping: nil) == nil, "a reply of exactly 1 MB is read")
    precondition(throwsError(atLimit + Data(" ".utf8)), "a reply over 1 MB is refused")
    precondition(UpdateCheck.maximumReply == 1_048_576)
    var huge = Data("[".utf8); for _ in 0..<40_000 { huge.append(Data(#"{"tag_name":"v9.0.0","html_url":"x"},"#.utf8)) }; huge.append(Data("{}]".utf8))
    precondition(huge.count > UpdateCheck.maximumReply && throwsError(huge))
    // Deep nesting must not crash the parser.
    precondition(throwsError(Data(String(repeating: "[", count: 200_000).utf8)))
    precondition(UpdateCheck.url.absoluteString == "https://api.github.com/repos/HEARTU2/webOSonmac/releases")
    precondition(UpdateCheck.userAgent == "webOSonmac")
    // The words the person reads.
    precondition(UpdateCheckError.timedOut.description == "GitHub did not answer within 5 seconds.")
    precondition(UpdateCheckError.offline.description.contains("could not be reached") && UpdateCheckError.rateLimited.description.contains("limiting"))
    precondition(UpdateCheckError.status(500).description.contains("500") && UpdateCheckError.tooLarge.description.contains("too large"))

    // Redirect policy.
    let policy = UpdateTransport.production
    func allowed(_ s: String) -> Bool { policy.allows(redirectTo: URL(string: s)!) }
    precondition(allowed("https://api.github.com/repositories/1/releases"))
    precondition(!allowed("http://api.github.com/repos/HEARTU2/webOSonmac/releases"))
    precondition(!allowed("https://github.com/HEARTU2/webOSonmac/releases"))
    precondition(!allowed("https://api.github.com.evil.example/x") && !allowed("https://evil.example/") && !allowed("https://user@api.github.com@evil.example/"))
    precondition(!allowed("https://api.github.com:8443/x") && !allowed("ftp://api.github.com/x") && !allowed("https://API.GITHUB.COM.evil.example/"))
    precondition(policy.requireHTTPS && policy.allowedHost == "api.github.com" && policy.timeout == 5 && policy.maxBytes == 1_048_576)

    // When a request is made at all.
    let version = v("0.2.0")
    func asked(_ arguments: [String] = ["/Applications/App"], enabled: Bool? = nil, environment: [String: String] = [:], running: AppVersion? = version) -> Bool {
        UpdateCheck.mayCheckAtLaunch(setting: enabled, arguments: arguments, environment: environment, running: running)
    }
    precondition(asked(), "on when nothing was chosen")
    precondition(asked(enabled: true) && !asked(enabled: false))
    precondition(asked(["/Applications/App", "--welcome"]) && asked(["/Applications/App", "-NSDocumentRevisionsDebugMode", "YES"]))
    for flag in ["--list-devices", "--prepare-device", "--self-test", "--runtime-self-test", "--auto-start", "--auto-quick-resume", "--something-new"] {
        precondition(!asked(["/Applications/App", flag]), "asked in \(flag)")
    }
    precondition(!asked(environment: ["WEBOS_DATA_ROOT": "/Volumes/Scratch/data"]), "a data root set for testing means no automatic request")
    precondition(!asked(environment: ["WEBOS_DATA_ROOT": ""]) , "set, even empty")
    precondition(asked(environment: ["HOME": "/Volumes/Scratch/home"]))
    precondition(!asked(running: nil), "a development build without a version asks nobody")

    // Nothing is sent when it may not be. A session that counts is the proof.
    var transport = UpdateTransport.production
    transport.protocolClasses = [CountingProtocol.self]
    func attempt(_ arguments: [String], enabled: Bool?, environment: [String: String] = [:], running: AppVersion? = version) -> Bool {
        let done = DispatchSemaphore(value: 0)
        let started = UpdateCheck.checkAtLaunch(setting: enabled, arguments: arguments, environment: environment, running: running, skipping: nil, transport: transport) { _ in done.signal() }
        if started { precondition(done.wait(timeout: .now() + 5) == .success, "no answer") }
        return started
    }
    CountingProtocol.requests = 0
    precondition(!attempt(["App"], enabled: false) && !attempt(["App", "--list-devices"], enabled: nil) && !attempt(["App", "--prepare-device", "2.2.4"], enabled: nil)
                 && !attempt(["App"], enabled: nil, environment: ["WEBOS_DATA_ROOT": "/Volumes/Scratch/data"]) && !attempt(["App"], enabled: nil, running: nil))
    precondition(CountingProtocol.requests == 0, "a request was made where none is allowed")
    precondition(attempt(["App"], enabled: nil) && CountingProtocol.requests == 1)
    // On demand, the same fetch runs whatever the setting and environment, and reports the answer.
    let outcome = DispatchSemaphore(value: 0)
    var seen: Result<ReleaseNotice?, UpdateCheckError>?
    UpdateCheck.check(running: version, skipping: nil, transport: transport) { seen = $0; outcome.signal() }
    precondition(outcome.wait(timeout: .now() + 5) == .success && CountingProtocol.requests == 2)
    if case .success(nil)? = seen {} else { fatalError("an empty list should be success with no news: \(String(describing: seen))") }
}

/// Fetches once from a loopback server and checks the outcome the python peer arranged.
private func updateFetch(kind: String, port: String) throws {
    var transport = UpdateTransport.production
    transport.url = URL(string: "http://127.0.0.1:\(port)/repos/HEARTU2/webOSonmac/releases")!
    transport.allowedHost = "127.0.0.1"
    transport.requireHTTPS = false
    if kind == "timeout" { transport.timeout = 0.6 }
    let done = DispatchSemaphore(value: 0)
    var result: Result<Data, UpdateCheckError>?
    let started = Date()
    _ = UpdateFetch.start(transport) { result = $0; done.signal() }
    precondition(done.wait(timeout: .now() + 8) == .success, "the fetch never finished")
    let took = Date().timeIntervalSince(started)
    switch (kind, result!) {
    case ("ok", .success(let data)): precondition(data == Data(#"[{"tag_name":"v0.3.0"}]"#.utf8), "wrong body")
    case ("status", .failure(.status(404))), ("rate-limited", .failure(.rateLimited)), ("redirect-away", .failure(.redirected)), ("redirect-https-downgrade", .failure(.redirected)),
         ("oversize", .failure(.tooLarge)), ("oversize-declared", .failure(.tooLarge)), ("timeout", .failure(.timedOut)): break
    case ("redirect-same-host", .success(let data)): precondition(data == Data("[]".utf8))
    default: fatalError("\(kind): unexpected \(result!)")
    }
    if kind == "timeout" { precondition(took < 3, "took \(took) s") }
}
