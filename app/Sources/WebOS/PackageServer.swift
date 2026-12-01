// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin
#if SWIFT_PACKAGE
import EmulatorCore
#endif

// MARK: - Single-package transfer (no directory listing or sibling files)

/// Serves one package on a private Unix socket. QEMU connects the guest to it, so
/// nothing listens on the Mac's network and the guest needs no network access.
package final class PackageHTTPServer {
    /// Where the guest finds it (see the `guestfwd` in the launch arguments).
    package static let guestAddress = "10.0.2.100"
    private let socketPath: String
    package let token = UUID().uuidString
    private let listener: Int32
    private let package: FileHandle
    private let size: UInt64
    private var stopped = false
    private let stateLock = NSLock()
    private let queue = DispatchQueue(label: "webos.package-transfer")

    package init(file: URL, socket socketURL: URL) throws {
        let fd = Darwin.open(file.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw errnoMessage("open package") }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            Darwin.close(fd)
            throw SocketError(message: "IPK import requires a regular file")
        }
        package = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        size = try package.seekToEnd()
        guard size > 0, size <= 512 * 1024 * 1024 else {
            try? package.close()
            throw SocketError(message: "IPK must be a regular package no larger than 512 MiB")
        }
        try package.seek(toOffset: 0)
        socketPath = socketURL.path
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw SocketError(message: "package socket path is too long")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw errnoMessage("package listener") }
        let listenerFD = listener
        unlink(socketPath)  // left by an interrupted transfer
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenerFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(socketPath, 0o600) == 0, listen(listener, 4) == 0 else {
            Darwin.close(listener)
            throw errnoMessage("package bind")
        }
        queue.async { self.serve() }
    }

    package func stop() {
        stateLock.lock()
        if !stopped {
            stopped = true
            shutdown(listener, SHUT_RDWR)
            Darwin.close(listener)
            unlink(socketPath)
        }
        stateLock.unlock()
    }

    private func serve() {
        defer { try? package.close() }
        while true {
            stateLock.lock(); let done = stopped; stateLock.unlock()
            if done { return }
            let fd = accept(listener, nil, nil)
            if fd < 0 { return }
            let client = Socket(fd: fd)
            client.setTimeouts(3)
            defer { client.close() }
            do {
                var request = Data()
                while request.range(of: Data("\r\n\r\n".utf8)) == nil {
                    request.append(try client.readAvailable(1024))
                    guard request.count <= 8192 else { throw SocketError(message: "HTTP header too long") }
                }
                let firstLine = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")[0]
                guard firstLine == "GET /\(token)/package.ipk HTTP/1.0" || firstLine == "GET /\(token)/package.ipk HTTP/1.1" else {
                    try client.writeAll(Data("HTTP/1.0 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8))
                    continue
                }
                client.setTimeouts(30)  // an emulated guest can pause while it writes
                try client.writeAll(Data("HTTP/1.0 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(size)\r\nConnection: close\r\n\r\n".utf8))
                try package.seek(toOffset: 0)
                var remaining = size
                while remaining > 0 {
                    guard let chunk = try package.read(upToCount: Int(min(remaining, 65536))), !chunk.isEmpty else {
                        throw SocketError(message: "package changed during transfer")
                    }
                    try client.writeAll(chunk)
                    remaining -= UInt64(chunk.count)
                }
            } catch { /* malformed requests receive no package bytes */ }
        }
    }
}
