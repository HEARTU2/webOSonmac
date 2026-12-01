// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import AppKit

// MARK: - RFB / VNC client

package protocol RFBDelegate: AnyObject {
    func rfb(didUpdateFrame image: CGImage, width: Int, height: Int)
    func rfb(didChangeSize width: Int, height: Int)
    func rfb(didFail message: String)
    func rfb(didConnect name: String)
}

package final class RFBClient {
    package weak var delegate: RFBDelegate?
    package init() {}
    private let sock = Socket()
    private let lock = NSLock()
    private var width = 0
    private var height = 0
    private var framebuffer: [UInt8] = []
    @Locked private var running = false  // cleared by disconnect, watched by the reader
    private var thread: Thread?
    private var bytesPerPixel = 4
    private var redShift = 16, greenShift = 8, blueShift = 0
    private let bufferLock = NSLock()
    private let writeLock = NSLock()
    @Locked private var firstFrame = false
    private var retryTimer: DispatchSourceTimer?

    package func connect(host: String = "127.0.0.1", port: UInt16 = 5901, timeout: TimeInterval = 8) throws {
        try sock.connect(host: host, port: port, timeout: timeout)
        try startConnectedSocket()
    }

    package func connect(path: String, timeout: TimeInterval = 8) throws {
        try sock.connectUnix(path: path, timeout: timeout)
        try startConnectedSocket()
    }

    private func startConnectedSocket() throws {
        try handshake()
        sock.retryOnTimeout = true
        running = true
        let t = Thread { [weak self] in
            guard let self else { return }
            self.readLoop()
            // Closed only here, once nothing can still be reading from it, so the
            // descriptor cannot be reused under the reader's feet.
            self.writeLock.lock()
            self.sock.close()
            self.writeLock.unlock()
        }
        t.stackSize = 1 << 20
        t.start()
        thread = t
        requestUpdate(incremental: false)
        startFrameRetry()
    }

    package func disconnect() {
        running = false
        retryTimer?.cancel(); retryTimer = nil
        writeLock.lock()
        sock.shutdown()  // wakes the reader, which then closes the socket
        writeLock.unlock()
    }

    private func send(_ data: Data) {
        writeLock.lock()
        defer { writeLock.unlock() }
        try? sock.writeAll(data)
    }

    private func startFrameRetry() {
        let q = DispatchQueue(label: "emulator.rfb.retry")
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 0.4, repeating: 0.4)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            if !self.running || self.firstFrame {
                t.cancel()
                return
            }
            self.requestUpdate(incremental: false)
        }
        t.resume()
        retryTimer = t
    }

    private func handshake() throws {
        let version = String(decoding: try sock.readExact(12), as: UTF8.self)
        guard version.hasPrefix("RFB ") else { throw SocketError(message: "not an RFB server") }
        // Always answer 3.8; QEMU supports it.
        send(Data("RFB 003.008\n".utf8))

        let count = try sock.readExact(1)[0]
        if count == 0 {
            let len = try readU32()
            guard len <= 1_048_576 else { throw SocketError(message: "VNC reason exceeds limit") }
            let reason = String(decoding: try sock.readExact(Int(len)), as: UTF8.self)
            throw SocketError(message: "VNC refused: \(reason)")
        }
        let types = try sock.readExact(Int(count))
        guard types.contains(1) else { throw SocketError(message: "VNC requires authentication") }
        send(Data([1]))                              // security type None

        let result = try readU32()
        if result != 0 {
            let len = try readU32()
            guard len <= 1_048_576 else { throw SocketError(message: "VNC reason exceeds limit") }
            let reason = String(decoding: try sock.readExact(Int(len)), as: UTF8.self)
            throw SocketError(message: "VNC auth failed: \(reason)")
        }

        send(Data([1]))                              // shared desktop

        let w = Int(try readU16())
        let h = Int(try readU16())
        try validateSize(w, h)
        let pf = try sock.readExact(16)
        bytesPerPixel = Int(pf[0]) / 8
        redShift = Int(pf[10]); greenShift = Int(pf[11]); blueShift = Int(pf[12])
        let nameLen = Int(try readU32())
        guard nameLen <= 1_048_576 else { throw SocketError(message: "VNC name exceeds limit") }
        let name = String(decoding: try sock.readExact(nameLen), as: UTF8.self)
        width = w; height = h
        framebuffer = [UInt8](repeating: 0, count: w * h * 4)

        // Ask for a format we can render directly: 32bpp BGRX, little endian.
        var setPF = Data([0, 0, 0, 0])               // message type 0, padding
        setPF.append(contentsOf: [32, 24, 0, 1])     // bpp, depth, big-endian, true colour
        setPF.append(contentsOf: be16(255)); setPF.append(contentsOf: be16(255)); setPF.append(contentsOf: be16(255))
        setPF.append(contentsOf: [16, 8, 0, 0, 0, 0]) // shifts, padding
        send(setPF)
        redShift = 16; greenShift = 8; blueShift = 0; bytesPerPixel = 4

        // Encodings: Raw, CopyRect, DesktopSize.
        var enc = Data([2, 0])                       // message type, padding
        enc.append(contentsOf: be16(3))              // number of encodings
        for e: Int32 in [0, 1, -223] { enc.append(contentsOf: be32(UInt32(bitPattern: e))) }
        send(enc)

        delegate?.rfb(didConnect: name)
        delegate?.rfb(didChangeSize: width, height: height)
        requestUpdate(incremental: false)
    }

    private func readU16() throws -> UInt16 {
        let d = try sock.readExact(2)
        return UInt16(d[0]) << 8 | UInt16(d[1])
    }
    private func readU32() throws -> UInt32 {
        let d = try sock.readExact(4)
        return UInt32(d[0]) << 24 | UInt32(d[1]) << 16 | UInt32(d[2]) << 8 | UInt32(d[3])
    }
    private func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xff)] }
    private func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
    }

    private func requestUpdate(incremental: Bool) {
        bufferLock.lock()
        let (width, height) = (self.width, self.height)
        bufferLock.unlock()
        guard running, width > 0, height > 0 else { return }
        var d = Data([3, incremental ? 1 : 0])
        d.append(contentsOf: be16(0)); d.append(contentsOf: be16(0))
        d.append(contentsOf: be16(UInt16(width))); d.append(contentsOf: be16(UInt16(height)))
        send(d)
    }

    private func readLoop() {
        while running {
            do {
                let type = try sock.readExact(1)[0]
                switch type {
                case 0:  // FramebufferUpdate
                    _ = try sock.readExact(1) // padding
                    let n = Int(try readU16())
                    guard n <= 4096 else { throw SocketError(message: "too many VNC rectangles") }
                    for _ in 0..<n {
                        let x = Int(try readU16())
                        let y = Int(try readU16())
                        let w = Int(try readU16())
                        let h = Int(try readU16())
                        let enc = Int32(bitPattern: try readU32())
                        if enc != -223 { try validateRect(x: x, y: y, w: w, h: h) }
                        if enc == 0 {
                            let raw = try sock.readExact(w * h * 4)
                            blit(raw, x: x, y: y, w: w, h: h)
                        } else if enc == 1 {
                            let sx = Int(try readU16())
                            let sy = Int(try readU16())
                            try validateRect(x: sx, y: sy, w: w, h: h)
                            copyRect(sx: sx, sy: sy, dx: x, dy: y, w: w, h: h)
                        } else if enc == -223 {
                            try validateSize(w, h)
                            resize(w: w, h: h)
                        } else {
                            throw SocketError(message: "unsupported VNC encoding \(enc)")
                        }
                    }
                    emitFrame()
                    requestUpdate(incremental: true)
                case 1:  // SetColourMapEntries
                    _ = try sock.readExact(3) // padding and first colour index
                    let n = Int(try readU16())
                    _ = try sock.readExact(n * 6)
                case 2:  // Bell
                    NSSound.beep()
                case 3:  // ServerCutText
                    _ = try sock.readExact(3)
                    let len = Int(try readU32())
                    guard len <= 1_048_576 else { throw SocketError(message: "VNC clipboard exceeds limit") }
                    _ = try sock.readExact(len)
                default:
                    throw SocketError(message: "unknown VNC message \(type)")
                }
            } catch {
                if running {
                    DispatchQueue.main.async { self.delegate?.rfb(didFail: error.localizedDescription) }
                }
                running = false
            }
        }
    }

    private func validateSize(_ w: Int, _ h: Int) throws {
        guard w > 0, h > 0, w <= 4096, h <= 4096, w * h <= 4_194_304 else {
            throw SocketError(message: "invalid or oversized VNC framebuffer")
        }
    }

    private func validateRect(x: Int, y: Int, w: Int, h: Int) throws {
        guard w > 0, h > 0, x >= 0, y >= 0, x + w <= width, y + h <= height else {
            throw SocketError(message: "VNC rectangle outside framebuffer")
        }
    }

    private func blit(_ raw: Data, x: Int, y: Int, w: Int, h: Int) {
        bufferLock.lock(); defer { bufferLock.unlock() }
        guard x >= 0, y >= 0, x + w <= width, y + h <= height else { return }
        raw.withUnsafeBytes { src in
            framebuffer.withUnsafeMutableBytes { dst in
                let s = src.bindMemory(to: UInt8.self)
                let d = dst.bindMemory(to: UInt8.self)
                for row in 0..<h {
                    var si = row * w * 4
                    var di = ((y + row) * width + x) * 4
                    for _ in 0..<w {
                        d[di] = s[si]
                        d[di + 1] = s[si + 1]
                        d[di + 2] = s[si + 2]
                        d[di + 3] = 255
                        si += 4; di += 4
                    }
                }
            }
        }
    }

    private func copyRect(sx: Int, sy: Int, dx: Int, dy: Int, w: Int, h: Int) {
        bufferLock.lock(); defer { bufferLock.unlock() }
        guard sx >= 0, sy >= 0, sx + w <= width, sy + h <= height,
              dx >= 0, dy >= 0, dx + w <= width, dy + h <= height else { return }
        var copy = [UInt8](repeating: 0, count: w * h * 4)
        for row in 0..<h {
            let src = ((sy + row) * width + sx) * 4
            let dst = row * w * 4
            for i in 0..<(w * 4) { copy[dst + i] = framebuffer[src + i] }
        }
        for row in 0..<h {
            let dst = ((dy + row) * width + dx) * 4
            for i in 0..<(w * 4) { framebuffer[dst + i] = copy[row * w * 4 + i] }
        }
    }

    private func resize(w: Int, h: Int) {
        guard w > 0, h > 0 else { return }
        bufferLock.lock()
        width = w; height = h
        framebuffer = [UInt8](repeating: 0, count: w * h * 4)
        bufferLock.unlock()
        DispatchQueue.main.async { self.delegate?.rfb(didChangeSize: w, height: h) }
    }

    package func snapshotImage() -> CGImage? {
        bufferLock.lock(); defer { bufferLock.unlock() }
        return makeImageLocked()
    }

    /// Fraction of sampled pixels that are not near-black.  Used by the host
    /// to tell "QEMU is up but the guest has not drawn yet" from a live UI.
    package func contentRatio() -> Double {
        bufferLock.lock(); defer { bufferLock.unlock() }
        guard width > 0, height > 0, !framebuffer.isEmpty else { return 0 }
        var lit = 0, total = 0
        var i = 0
        let stride = max(4, (framebuffer.count / 4 / 4096) * 4)
        while i + 3 < framebuffer.count {
            if framebuffer[i] > 12 || framebuffer[i + 1] > 12 || framebuffer[i + 2] > 12 { lit += 1 }
            total += 1
            i += stride
        }
        return total > 0 ? Double(lit) / Double(total) : 0
    }

    private func emitFrame() {
        firstFrame = true
        bufferLock.lock()
        let img = makeImageLocked()
        let w = width, h = height
        bufferLock.unlock()
        guard let img else { return }
        DispatchQueue.main.async { self.delegate?.rfb(didUpdateFrame: img, width: w, height: h) }
    }

    private func makeImageLocked() -> CGImage? {
        guard width > 0, height > 0, framebuffer.count == width * height * 4 else { return nil }
        let data = Data(framebuffer)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: info, provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }
}
