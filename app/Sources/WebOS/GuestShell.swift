// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if SWIFT_PACKAGE
import EmulatorCore
#endif

// MARK: - Guest developer shell

package enum GuestShell {
    package static func run(_ command: String, socket: URL, timeout: TimeInterval = 30) throws -> String {
        let sock = Socket()
        try sock.connectUnix(path: socket.path, timeout: timeout)
        defer { sock.close() }
        let marker = "__WEBOS_DONE_\(UInt32.random(in: 0..<UInt32.max))__"
        let payload = command + "\nprintf '\n\(marker):%d\n' $?\n"
        try sock.writeAll(Data(payload.utf8))
        var out = Data()
        while true {
            out.append(try sock.readAvailable(65536))
            guard out.count <= 4 * 1024 * 1024 else { throw SocketError(message: "guest response exceeds limit") }
            let text = String(decoding: out, as: UTF8.self).replacingOccurrences(of: "\r", with: "")
            if let markerRange = text.range(of: "\n\(marker):"),
               let end = text[markerRange.upperBound...].firstIndex(of: "\n") {
                let code = Int(text[markerRange.upperBound..<end])
                let output = String(text[..<markerRange.lowerBound])
                guard code == 0 else { throw SocketError(message: "Guest command failed (exit \(code.map(String.init) ?? "invalid")): \(output)") }
                return output
            }
        }
    }
}
