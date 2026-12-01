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
