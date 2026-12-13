// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only

import Darwin
import Foundation

/// Tells whether a process id written in a pid file still belongs to the machine that
/// wrote it. A pid file survives a crash or a forced quit, and the number can then be
/// given to any other program; "a process with that number exists" is not an answer.
package enum RunningMachine {
    /// True when `pid` is a live process of this user started with `-pidfile` naming `pidFile`
    /// (which is how the machine is started).
    package static func owns(pid: pid_t, pidFile: URL) -> Bool {
        guard pid > 0, let arguments = arguments(of: pid) else { return false }
        let wanted = pidFile.resolvingSymlinksInPath().path
        for (index, argument) in arguments.enumerated() where argument == "-pidfile" && index + 1 < arguments.count {
            if URL(fileURLWithPath: arguments[index + 1]).resolvingSymlinksInPath().path == wanted { return true }
        }
        return false
    }

    /// The number in `pidFile`, if the file holds one.
    package static func pid(in pidFile: URL) -> pid_t? {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The machine named by `pidFile`, if it is running.
    package static func running(pidFile: URL) -> pid_t? {
        guard let pid = pid(in: pidFile), owns(pid: pid, pidFile: pidFile) else { return nil }
        return pid
    }

    /// The arguments of a process, from the kernel; nil when it does not exist or is not this user's.
    private static func arguments(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let count = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var parts = buffer[MemoryLayout<Int32>.size..<size].split(separator: 0, omittingEmptySubsequences: false)
        // The program's own path, then padding, then `count` arguments.
        guard !parts.isEmpty else { return nil }
        parts.removeFirst()
        while let first = parts.first, first.isEmpty { parts.removeFirst() }
        return parts.prefix(Int(count)).map { String(decoding: $0, as: UTF8.self) }
    }
}
