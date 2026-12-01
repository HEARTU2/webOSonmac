// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if SWIFT_PACKAGE
import EmulatorCore
#endif

// MARK: - WTP touch client

package final class TouchClient {
    private let sock = Socket()
    private let lock = NSLock()
    package private(set) var width = 0
    package private(set) var height = 0
    private var pressed = false

    package static let magic: UInt32 = 0x31435457   // WTC1
    package static let replyMagic: UInt32 = 0x31525457
    package static let batch: UInt16 = 1
    package static let hello: UInt16 = 2
    package static let abort: UInt16 = 3
    package static let ping: UInt16 = 4
    package static let trace: UInt16 = 5

    package static let down: UInt16 = 1
    package static let move: UInt16 = 2
    package static let up: UInt16 = 3
    package static let cancel: UInt16 = 5

    package init(path: String, timeout: TimeInterval = 5) throws {
        try sock.connectUnix(path: path, timeout: timeout)
        let info = try hello()
        width = info.0
        height = info.1
    }

    deinit { close() }

    private func sendHeader(_ kind: UInt16, _ count: UInt16) throws {
        var d = Data()
        d.append(contentsOf: withUnsafeBytes(of: TouchClient.magic.littleEndian) { Array($0) })
        d.append(contentsOf: withUnsafeBytes(of: kind.littleEndian) { Array($0) })
        d.append(contentsOf: withUnsafeBytes(of: count.littleEndian) { Array($0) })
        try sock.writeAll(d)
    }

    private func readStatus() throws {
        let r = try sock.readExact(8)
        let magic = r.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let status = r.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int32.self) }
        guard magic == TouchClient.replyMagic, status >= 0 else {
            throw SocketError(message: "touch daemon rejected request")
        }
    }

    @discardableResult
    package func hello() throws -> (Int, Int) {
        lock.lock(); defer { lock.unlock() }
        try sendHeader(TouchClient.hello, 0)
        let r = try sock.readExact(24)
        let magic = r.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let status = r.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int32.self) }
        let w = r.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: Int32.self) }
        let h = r.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: Int32.self) }
        guard magic == TouchClient.replyMagic, status >= 0 else {
            throw SocketError(message: "touch hello failed")
        }
        let version = r.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self) }
        guard version == 1, w > 0, h > 0, w <= 4096, h <= 4096 else {
            throw SocketError(message: "unsupported touch protocol or invalid geometry")
        }
        width = Int(w); height = Int(h)
        return (width, height)
    }

    package func ping() throws {
        lock.lock(); defer { lock.unlock() }
        try sendHeader(TouchClient.ping, 0)
        let reply = try sock.readExact(12)
        let magic = reply.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let status = reply.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int32.self) }
        guard magic == TouchClient.replyMagic, status == 0 else {
            throw SocketError(message: "touch heartbeat rejected")
        }
    }

    /// One batch. dt values are microseconds relative to the previous event.
    package func batch(_ events: [(UInt32, UInt16, Int16, Int16)]) throws {
        lock.lock(); defer { lock.unlock() }
        guard !events.isEmpty, events.count <= 4096 else { throw SocketError(message: "invalid touch batch length") }
        try sendHeader(TouchClient.batch, UInt16(events.count))
        var d = Data()
        for (dt, type, x, y) in events {
            d.append(contentsOf: withUnsafeBytes(of: dt.littleEndian) { Array($0) })
            d.append(contentsOf: withUnsafeBytes(of: type.littleEndian) { Array($0) })
            d.append(contentsOf: withUnsafeBytes(of: x.littleEndian) { Array($0) })
            d.append(contentsOf: withUnsafeBytes(of: y.littleEndian) { Array($0) })
            d.append(contentsOf: [0, 0])
        }
        try sock.writeAll(d)
        try readStatus()
    }

    package func down(x: Int, y: Int) throws {
        let px = Int16(max(0, min(width - 1, x)))
        let py = Int16(max(0, min(height - 1, y)))
        try batch([(0, TouchClient.down, px, py)])
        pressed = true
    }

    package func move(x: Int, y: Int) throws {
        guard pressed else { return }
        try batch([(0, TouchClient.move, Int16(max(0, min(width - 1, x))),
                    Int16(max(0, min(height - 1, y))))])
    }

    package func up() throws {
        guard pressed else { return }
        pressed = false
        try batch([(0, TouchClient.up, 0, 0)])
    }

    package func abortGesture() throws {
        pressed = false
        try batch([(0, TouchClient.cancel, 0, 0)])
    }

    package func close() {
        // Closing the stream releases the guest's gesture; never block teardown
        // trying to send on a connection that may already have been replaced.
        pressed = false
        sock.close()
    }

}
