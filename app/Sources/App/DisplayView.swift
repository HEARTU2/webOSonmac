// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

// MARK: - Display surface

final class DisplayView: NSView {
    var deviceSize = CGSize(width: 480, height: 800) {
        didSet { if oldValue != deviceSize { cancelInput() } }
    }
    var showDeviceFrame = false { didSet { needsDisplay = true } }
    var integerScaling = false { didSet { needsDisplay = true } }
    var onDown: ((Int, Int) -> Void)?
    var onMove: ((Int, Int) -> Void)?
    var onUp: (() -> Void)?
    var onKey: (([String]) -> Void)?
    var onBack: (() -> Void)?
    var onFiles: (([URL]) -> Void)?

    private var currentImage: CGImage?
    private var lastPoint: CGPoint = .zero
    private var dragging = false
    private var scrollActive = false
    private var scrollPoint = CGPoint.zero
    private var scrollPending = CGVector.zero
    private var scrollGeneration: UInt64 = 0
    private var lastScrollTime: TimeInterval = 0
    private var windowObservers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isFlipped: Bool { false }

    func setImage(_ image: CGImage, size: CGSize) {
        currentImage = image
        if size.width > 0 { deviceSize = size }
        needsDisplay = true
    }

    func image(at point: NSPoint) -> CGPoint? {
        let r = contentRect()
        guard r.width > 0, r.height > 0, deviceSize.width > 0, deviceSize.height > 0,
              point.x.isFinite, point.y.isFinite, r.contains(point) else { return nil }
        let nx = (point.x - r.minX) / r.width
        let ny = 1.0 - (point.y - r.minY) / r.height
        return CGPoint(x: min(deviceSize.width - 1, max(0, nx * deviceSize.width)),
                       y: min(deviceSize.height - 1, max(0, ny * deviceSize.height)))
    }

    private func contentRect() -> NSRect {
        imageRect()
    }

    private func imageRect() -> NSRect {
        let margin: CGFloat = showDeviceFrame ? 20 : 6
        let avail = bounds.insetBy(dx: margin, dy: margin)
        guard deviceSize.width > 0, deviceSize.height > 0 else { return avail }
        var scale = min(avail.width / deviceSize.width, avail.height / deviceSize.height)
        if integerScaling {
            // Integer scaling in physical display pixels. Retina point sizes are
            // fractional relative to the guest framebuffer, so quantise using
            // the actual backing scale rather than blurring at 1.37x, for example.
            let backing = window?.backingScaleFactor ?? 2
            scale = max(1 / backing, floor(scale * backing) / backing)
        }
        let w = deviceSize.width * scale
        let h = deviceSize.height * scale
        return NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(bounds)
        guard let img = currentImage else {
            let attrs: [NSAttributedString.Key: Any] = [
                .foregroundColor: NSColor(calibratedWhite: 0.45, alpha: 1),
                .font: NSFont.systemFont(ofSize: 14, weight: .light)
            ]
            let s = "Waiting for the guest display…"
            let size = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                   withAttributes: attrs)
            return
        }
        let r = contentRect()
        if showDeviceFrame {
            let bezel = r.insetBy(dx: -14, dy: -14)
            let path = CGPath(roundedRect: bezel, cornerWidth: 26, cornerHeight: 26, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(NSColor(calibratedWhite: 0.11, alpha: 1).cgColor)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(NSColor(calibratedWhite: 0.34, alpha: 1).cgColor)
            ctx.setLineWidth(2)
            ctx.strokePath()
            // speaker slit, a generic historical cue (no vendor artwork)
            let slit = NSRect(x: bezel.midX - 28, y: bezel.maxY - 8, width: 56, height: 3)
            ctx.setFillColor(NSColor(calibratedWhite: 0.3, alpha: 1).cgColor)
            ctx.fill(slit)
        }
        ctx.interpolationQuality = integerScaling ? .none : .high
        ctx.draw(img, in: r)
        ctx.setStrokeColor(NSColor(calibratedWhite: 0.25, alpha: 1).cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(r.insetBy(dx: -0.5, dy: -0.5))
    }

    override func mouseDown(with event: NSEvent) {
        cancelInput()
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        guard let g = image(at: p) else { return }
        lastPoint = p
        dragging = true
        if ProcessInfo.processInfo.environment["WEBOS_INPUT_TRACE"] == "1" {
            print("INPUT mouseDown window=\(event.locationInWindow) view=\(p) guest=\(g) geometry=\(deviceSize) bounds=\(bounds)")
        }
        onDown?(Int(g.x), Int(g.y))
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard let g = image(at: p) else { return }
        lastPoint = p
        onMove?(Int(g.x), Int(g.y))
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        if let g = image(at: convert(event.locationInWindow, from: nil)) {
            onMove?(Int(g.x), Int(g.y))
        }
        onUp?()
    }

    /// Translate a wheel/trackpad scroll into a paced touchscreen drag. The
    /// pointer identifies the target scrolling surface; the guest keeps its own
    /// scrolling physics and receives the same WTP path as an ordinary drag.
    override func scrollWheel(with event: NSEvent) {
        scroll(at: convert(event.locationInWindow, from: nil),
               deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
               precise: event.hasPreciseScrollingDeltas)
    }

    func scroll(at point: NSPoint, deltaX: CGFloat, deltaY: CGFloat, precise: Bool) {
        guard !dragging, deltaX.isFinite, deltaY.isFinite,
              let guest = image(at: point), deviceSize.width > 1, deviceSize.height > 1 else { return }
        let rect = contentRect()
        let multiplier: CGFloat = precise ? 1 : 10
        let dx = deltaX * multiplier * deviceSize.width / rect.width
        let dy = deltaY * multiplier * deviceSize.height / rect.height
        guard abs(dx) + abs(dy) > 0 else { return }
        if !scrollActive {
            scrollGeneration &+= 1
            scrollActive = true
            scrollPoint = guest
            onDown?(Int(guest.x), Int(guest.y))
            scheduleScrollTick(generation: scrollGeneration)
        }
        // Bound accumulated work: a large or synthetic wheel event must never
        // leave a touch held for minutes after the user has stopped scrolling.
        scrollPending.dx = max(-deviceSize.width, min(deviceSize.width, scrollPending.dx + dx))
        scrollPending.dy = max(-deviceSize.height, min(deviceSize.height, scrollPending.dy + dy))
        lastScrollTime = ProcessInfo.processInfo.systemUptime
    }

    private func scheduleScrollTick(generation: UInt64) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) { [weak self] in
            guard let self, self.scrollActive, self.scrollGeneration == generation else { return }
            let dx = max(-24, min(24, self.scrollPending.dx * 0.5))
            let dy = max(-24, min(24, self.scrollPending.dy * 0.5))
            self.scrollPending.dx -= dx
            self.scrollPending.dy -= dy
            let next = CGPoint(x: max(0, min(self.deviceSize.width - 1, self.scrollPoint.x + dx)),
                               y: max(0, min(self.deviceSize.height - 1, self.scrollPoint.y + dy)))
            if Int(next.x) != Int(self.scrollPoint.x) || Int(next.y) != Int(self.scrollPoint.y) {
                self.onMove?(Int(next.x), Int(next.y))
            }
            self.scrollPoint = next
            if abs(self.scrollPending.dx) + abs(self.scrollPending.dy) < 0.5 &&
                ProcessInfo.processInfo.systemUptime - self.lastScrollTime > 0.08 {
                self.cancelInput()
            } else {
                self.scheduleScrollTick(generation: generation)
            }
        }
    }

    /// Cancels pending wheel ticks as well as a physical drag. A generation
    /// token prevents delayed callbacks from sending moves into a later gesture.
    func cancelInput() {
        let needsRelease = dragging || scrollActive
        dragging = false
        scrollActive = false
        scrollPending = .zero
        scrollGeneration &+= 1
        if needsRelease { onUp?() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        cancelInput()
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        windowObservers.removeAll()
        if let window = newWindow {
            for notification in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
                windowObservers.append(NotificationCenter.default.addObserver(forName: notification,
                    object: window, queue: .main) { [weak self] _ in self?.cancelInput() })
            }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    deinit {
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
    }

    override func rightMouseDown(with event: NSEvent) {
        onBack?()
    }

    override func keyDown(with event: NSEvent) {
        guard let codes = KeyMap.codes(for: event) else {
            super.keyDown(with: event)
            return
        }
        onKey?(codes)
    }

    // MARK: drag & drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        files(from: sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = files(from: sender)
        guard !urls.isEmpty else { return false }
        onFiles?(urls)
        return true
    }

    private func files(from info: NSDraggingInfo) -> [URL] {
        guard let items = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                               options: nil) as? [URL] else { return [] }
        return items.filter { $0.pathExtension.lowercased() == "ipk" }
    }
}

// MARK: - Gesture area (phone profile)

final class GestureAreaView: NSView {
    var onHome: (() -> Void)?
    var onBack: (() -> Void)?
    var enabled = true { didSet { needsDisplay = true } }

    private var downPoint: NSPoint = .zero
    private var downTime: TimeInterval = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 1).cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor(calibratedWhite: 0.075, alpha: 1).cgColor)
        ctx.fill(bounds)
        ctx.setStrokeColor(NSColor(calibratedWhite: 0.22, alpha: 1).cgColor)
        ctx.setLineWidth(1)
        ctx.move(to: NSPoint(x: 0, y: bounds.height - 0.5))
        ctx.addLine(to: NSPoint(x: bounds.width, y: bounds.height - 0.5))
        ctx.strokePath()

        // Three soft " gesture " marks, reminiscent of the Pre's gesture area.
        let cy = bounds.height * 0.42
        let cx = bounds.midX
        for i in -1...1 {
            let w: CGFloat = 10
            let x = cx + CGFloat(i) * 22 - w / 2
            let alpha: CGFloat = i == 0 ? 0.55 : 0.25
            ctx.setFillColor(NSColor(calibratedWhite: 0.85, alpha: alpha).cgColor)
            let r = NSRect(x: x, y: cy - 2, width: w, height: 4)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.fillPath()
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor(calibratedWhite: 0.5, alpha: 1),
            .font: NSFont.systemFont(ofSize: 10, weight: .medium)
        ]
        let hint = "tap = cards   •   swipe → = back"
        let size = hint.size(withAttributes: attrs)
        hint.draw(at: NSPoint(x: bounds.width - size.width - 12, y: 8), withAttributes: attrs)
    }

    override func mouseDown(with event: NSEvent) {
        downPoint = convert(event.locationInWindow, from: nil)
        downTime = event.timestamp
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let dx = p.x - downPoint.x
        let dt = event.timestamp - downTime
        if abs(dx) > 40 {
            if dx > 0 { onBack?() }
        } else if dt < 0.6 {
            onHome?()
        }
    }
}
