// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - QMP

package final class QMPClient {
    private let sock = Socket()
    private let lock = NSLock()
    private var buffer = Data()

    package init(path: String, timeout: TimeInterval = 5) throws {
        try sock.connectUnix(path: path, timeout: timeout)
        _ = try readMessage()                 // greeting
        _ = try command("qmp_capabilities")
    }

    deinit { sock.close() }

    private func readMessage() throws -> [String: Any] {
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: 0..<nl)
                buffer.removeSubrange(0...nl)
                if line.isEmpty { continue }
                if let obj = try JSONSerialization.jsonObject(with: line) as? [String: Any] {
                    return obj
                }
                continue
            }
            guard buffer.count < 4 * 1024 * 1024 else { throw SocketError(message: "QMP message exceeds limit") }
            buffer.append(try sock.readAvailable(65536))
        }
    }

    package func command(_ name: String, _ args: [String: Any] = [:], timeout: TimeInterval = 30) throws -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        sock.setTimeouts(timeout)
        var msg: [String: Any] = ["execute": name]
        if !args.isEmpty { msg["arguments"] = args }
        let data = try JSONSerialization.data(withJSONObject: msg)
        try sock.writeAll(data + Data([0x0A]))
        while true {
            let reply = try readMessage()
            if let error = reply["error"] as? [String: Any] {
                throw SocketError(message: "QMP \(name): \(error["desc"] as? String ?? "command failed")")
            }
            if reply["return"] != nil { return reply }
        }
    }

    package func hmp(_ line: String) throws -> String {
        let r = try command("human-monitor-command", ["command-line": line])
        guard let output = r["return"] as? String else { throw SocketError(message: "invalid HMP response") }
        if ["savevm", "loadvm", "delvm"].contains(line.split(separator: " ").first.map(String.init) ?? ""),
           !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw SocketError(message: output)
        }
        return output
    }

    package func quit() {
        _ = try? command("quit", timeout: 1)
    }

    /// Waits for a command in progress, which may be on another thread.
    package func close() {
        lock.lock(); defer { lock.unlock() }
        sock.close()
    }
}
