// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

// MARK: - POSIX socket helper

package struct SocketError: LocalizedError {
    package let message: String
    package init(message: String) { self.message = message }
    package var errorDescription: String? { message }
}

package func errnoMessage(_ prefix: String) -> SocketError {
    SocketError(message: "\(prefix): \(String(cString: strerror(errno)))")
}

package final class Socket {
    package private(set) var fd: Int32 = -1
    package var retryOnTimeout = false

    package init(fd: Int32 = -1) { self.fd = fd }
    deinit { close() }

    package func connect(host: String, port: UInt16, timeout: TimeInterval = 5) throws {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            throw SocketError(message: "bad IPv4 address \(host)")
        }
        let s = socket(AF_INET, SOCK_STREAM, 0)
        if s < 0 { throw errnoMessage("socket") }
        fd = s
        setTimeouts(timeout)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 { close(); throw errnoMessage("connect \(host):\(port)") }
    }

    package func connectUnix(path: String, timeout: TimeInterval = 5) throws {
        var addr = sockaddr_un()
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard bytes.count <= maxLen else { throw SocketError(message: "unix path too long") }
        withUnsafeMutableBytes(of: &addr.sun_path) { dst in
            dst.copyBytes(from: bytes)
            dst[bytes.count] = 0
        }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        if s < 0 { throw errnoMessage("socket unix") }
        fd = s
        setTimeouts(timeout)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if rc != 0 { close(); throw errnoMessage("connect unix \(path)") }
    }

    package func setTimeouts(_ seconds: TimeInterval) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - Double(Int(seconds))) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    package func writeAll(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: off), raw.count - off)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { throw errnoMessage("write") }
                off += n
            }
        }
    }

    package func readExact(_ n: Int) throws -> Data {
        guard n >= 0, n <= 64 * 1024 * 1024 else { throw SocketError(message: "socket payload exceeds limit") }
        var out = Data(count: n)
        try out.withUnsafeMutableBytes { raw in
            var off = 0
            while off < n {
                let got = Darwin.read(fd, raw.baseAddress!.advanced(by: off), n - off)
                if got == 0 { throw SocketError(message: "connection closed") }
                if got < 0 {
                    if errno == EINTR { continue }
                    if retryOnTimeout && (errno == EAGAIN || errno == EWOULDBLOCK) { continue }
                    throw errnoMessage("read")
                }
                off += got
            }
        }
        return out
    }

    package func readAvailable(_ maxBytes: Int) throws -> Data {
        var buf = [UInt8](repeating: 0, count: maxBytes)
        let got = Darwin.read(fd, &buf, maxBytes)
        if got == 0 { throw SocketError(message: "connection closed") }
        if got < 0 {
            if errno == EINTR { return Data() }
            if retryOnTimeout && (errno == EAGAIN || errno == EWOULDBLOCK) { return Data() }
            throw errnoMessage("read")
        }
        return Data(buf[0..<got])
    }

    /// Ends the connection and wakes a blocked reader without releasing the
    /// descriptor.
    package func shutdown() {
        if fd >= 0 { Darwin.shutdown(fd, SHUT_RDWR) }
    }

    package func close() {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }
}
