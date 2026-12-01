// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - Saving guest data before a stop

/// A key combination that makes a guest write out its data, and how long to give
/// it. The step ends once the guest has written nothing for `quiet` seconds, but
/// never before `atLeast` or after `atMost`.
package struct FlushStep {
    package let keys: [String]
    package let atLeast: TimeInterval
    package let quiet: TimeInterval
    package let atMost: TimeInterval

    package init(keys: [String], atLeast: TimeInterval, quiet: TimeInterval, atMost: TimeInterval) {
        self.keys = keys
        self.atLeast = atLeast
        self.quiet = quiet
        self.atMost = atMost
    }
}

/// For a guest that ignores the power button: have it save its data while it is
/// still running, so that stopping the machine does not lose it. The guest sends
/// no acknowledgement, so completion is judged from its disk writes.
package enum GuestFlush {
    /// Sends each step in turn. Returns false if a step could not be sent or
    /// watched, or if the guest was still writing when its time ran out.
    package static func run(_ steps: [FlushStep], control: QMPClient, running: () -> Bool = { true }) -> Bool {
        var settled = true
        for step in steps {
            do {
                var written = try bytesWritten(control)
                let keys = step.keys.map { ["type": "qcode", "data": $0] }
                _ = try control.command("send-key", ["keys": keys], timeout: 2)
                let began = Date()
                var changed = began
                while true {
                    guard running() else { return false }
                    Thread.sleep(forTimeInterval: 0.1)
                    let now = try bytesWritten(control)
                    if now != written { written = now; changed = Date() }
                    let elapsed = Date().timeIntervalSince(began)
                    if elapsed >= step.atLeast && Date().timeIntervalSince(changed) >= step.quiet { break }
                    if elapsed >= step.atMost { settled = false; break }
                }
            } catch { return false }
        }
        return settled
    }

    /// Bytes the guest has written to all of its disks so far.
    private static func bytesWritten(_ control: QMPClient) throws -> Int {
        let reply = try control.command("query-blockstats", timeout: 2)
        guard let devices = reply["return"] as? [[String: Any]] else {
            throw SocketError(message: "disk statistics are unavailable")
        }
        return devices.reduce(0) { $0 + (($1["stats"] as? [String: Any])?["wr_bytes"] as? Int ?? 0) }
    }
}
