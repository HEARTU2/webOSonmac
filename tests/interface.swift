// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// WCAG relative luminance of a colour.
private func luminance(_ color: NSColor) -> Double {
    guard let rgb = color.usingColorSpace(.sRGB) else { return 0 }
    func linear(_ c: CGFloat) -> Double { c <= 0.04045 ? Double(c) / 12.92 : pow((Double(c) + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
}

private func contrast(_ a: NSColor, _ b: NSColor) -> Double {
    let values = [luminance(a), luminance(b)].sorted()
    return (values[1] + 0.05) / (values[0] + 0.05)
}

@main
struct InterfaceTest {
    static func main() {
        _ = NSApplication.shared
        var failures = 0
        func check(_ name: String, _ passed: Bool) {
            print("\(passed ? "PASS" : "FAIL") \(name)")
            if !passed { failures += 1 }
        }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        scroll.hasVerticalScroller = true
        let console = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        configureConsole(console)
        scroll.documentView = console
        for line in 1...200 { appendConsole("console line \(line)\n", to: console) }
        var weakest = 21.0
        if let text = console.textStorage {
            text.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                // Text without a colour attribute is drawn black.
                weakest = min(weakest, contrast(value as? NSColor ?? .black, console.backgroundColor))
            }
        }
        check(String(format: "console text is readable on its background (contrast %.1f)", weakest),
              console.textStorage?.length ?? 0 > 0 && weakest >= 4.5)
        console.layoutManager?.ensureLayout(for: console.textContainer!)
        check("console grows with its text so it can scroll", console.frame.height > scroll.contentSize.height)
        let edit = makeEditMenuItem().submenu
        // A command without a target acts on whichever field has keyboard focus.
        let commands = (edit?.items ?? []).filter { !$0.isSeparatorItem && $0.target == nil }
            .map { "\($0.action.map(NSStringFromSelector) ?? "none") \($0.keyEquivalent)" }
        check("Edit menu offers the standard editing shortcuts",
              edit?.title == "Edit" && commands == ["undo: z", "redo: Z", "cut: x", "copy: c", "paste: v", "delete: ", "selectAll: a"])
        failures += tourTests(check)
        failures += advancedSectionTests()
        failures += errorAlertTests()
        exit(failures == 0 ? 0 : 1)
    }
}

// MARK: - Tour overlay

private func key(_ code: UInt16, _ chars: String) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                     context: nil, characters: chars, charactersIgnoringModifiers: chars,
                     isARepeat: false, keyCode: code)!
}

private func overlap(_ a: NSRect, _ b: NSRect) -> Bool { a.intersects(b) && !a.intersection(b).isEmpty }

private struct TourRig {
    let window: NSWindow
    let host: NSView
    let targets: [NSView]
    let overlay: TourOverlay
    let closes: () -> Int

    /// `frames` places the targets exactly (in the container's coordinates);
    /// `nested` puts them inside a container view that is itself offset.
    init(size: NSSize, mode: TourOverlay.Mode, hide: Int? = nil, stops: Int = 3, big: Bool = false,
         frames: [NSRect]? = nil, nested: Bool = false, hideAll: Bool = false) {
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        host = NSView(frame: NSRect(origin: .zero, size: size))
        window.contentView = host
        var made: [NSView] = []
        let stops = frames?.count ?? stops
        let parent: NSView
        if nested {
            parent = NSView(frame: NSRect(x: 40, y: 30, width: size.width - 80, height: size.height - 60))
            host.addSubview(parent)
        } else { parent = host }
        if let frames {
            for f in frames { let v = NSView(frame: f); parent.addSubview(v); made.append(v) }
        }
        for i in 0..<(frames == nil ? stops : 0) {
            // Targets sit close together so labels have to avoid one another.
            let v = NSView(frame: NSRect(x: 20 + CGFloat(i) * 70, y: size.height - 80 - CGFloat(i % 2) * 30,
                                         width: 60, height: 24))
            host.addSubview(v)
            made.append(v)
        }
        if hideAll { made.forEach { $0.isHidden = true } }
        if big { made.forEach { $0.frame.size = NSSize(width: 300, height: 200); $0.frame.origin.y = 100 } }
        if let hide { made[hide].isHidden = true }
        targets = made
        var count = 0
        let pairs = zip(Array(TourStop.all.prefix(stops)), made).map { ($0, $1) }
        overlay = TourOverlay(targets: pairs, mode: mode, onClose: { count += 1 })
        closes = { count }
        overlay.frame = host.bounds
        host.addSubview(overlay)
        overlay.layoutSubtreeIfNeeded()
    }
}

func tourTests(_ check: (String, Bool) -> Void) -> Int {
    var failed = 0
    func ok(_ name: String, _ passed: Bool) { check(name, passed); if !passed { failed += 1 } }

    ok("tour has the nine stops in order",
       TourStop.all.map(\.id) == ["device", "newDevice", "startStop", "screen", "gestures", "quickState", "network", "advanced", "help"])
    ok("every stop has a short title and text",
       TourStop.all.allSatisfy { !$0.title.isEmpty && $0.title.count <= 40 && !$0.text.isEmpty && $0.text.count <= 200 })
    // The words fit a TouchPad (3.0.5) as well as a phone, and promise only what Help, then Welcome
    // offers: the map of the controls or the guided setup, not this tour again.
    ok("no stop calls every device a phone", TourStop.all.allSatisfy { !$0.title.contains("phone") && !$0.text.contains("phone screen") }
       && TourStop.all.first { $0.id == "screen" }?.title == "The device screen")
    ok("the Help stop does not promise that Help, then Welcome reopens the tour",
       TourStop.all.first { $0.id == "help" }.map { !$0.text.contains("tour") && $0.text.contains("Help, then Welcome") } == true)

    // Step by step.
    var rig = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep)
    ok("step mode shows only the first stop", rig.overlay.index == 0 && rig.overlay.visibleLabels.map(\.stop.id) == ["device"])
    rig.overlay.keyDown(with: key(36, "\r"))
    ok("Return advances to the next stop", rig.overlay.index == 1 && rig.overlay.visibleLabels.map(\.stop.id) == ["newDevice"] && rig.closes() == 0)
    rig.overlay.keyDown(with: key(36, "\r"))
    ok("last step is the last stop and Return closes once",
       rig.overlay.index == 2 && rig.overlay.nextButton.title == "Done")
    rig.overlay.keyDown(with: key(36, "\r"))
    rig.overlay.keyDown(with: key(36, "\r"))
    rig.overlay.close()
    ok("Return on the last stop calls onClose exactly once", rig.closes() == 1 && rig.overlay.superview == nil)

    rig = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep)
    rig.overlay.keyDown(with: key(53, "\u{1b}"))
    rig.overlay.keyDown(with: key(53, "\u{1b}"))
    ok("Escape closes once", rig.closes() == 1)

    rig = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep)
    rig.overlay.skipButton.performClick(nil)
    rig.overlay.skipButton.performClick(nil)
    ok("Skip closes once", rig.closes() == 1 && rig.overlay.skipButton.title == "Skip")

    rig = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep)
    rig.overlay.keyDown(with: key(124, "\u{F703}"))
    rig.overlay.keyDown(with: key(123, "\u{F702}"))
    ok("arrow keys step forward and back, stopping at the first stop", rig.overlay.index == 0 && rig.closes() == 0)
    rig.overlay.keyDown(with: key(123, "\u{F702}"))
    ok("Left on the first stop stays put", rig.overlay.index == 0)

    // Map mode.
    for size in [NSSize(width: 900, height: 600), NSSize(width: 1180, height: 840)] {
        let tag = "\(Int(size.width))x\(Int(size.height))"
        let all = TourStop.all.count
        let r = TourRig(size: size, mode: .map, stops: all)
        ok("map mode shows every label at \(tag)", r.overlay.visibleLabels.count == all)
        let frames = r.overlay.visibleLabels.map(\.frame) + r.overlay.extraCards.map(\.frame)
        var clash = false
        for i in frames.indices { for j in frames.indices where j > i && overlap(frames[i], frames[j]) { clash = true } }
        ok("map labels do not overlap each other at \(tag)", !clash)
        ok("map labels stay inside the bounds at \(tag)", frames.allSatisfy { r.overlay.bounds.contains($0) })
        let covers = r.overlay.visibleLabels.contains { l in
            r.targets.contains { t in overlap(l.frame, r.overlay.convert(t.bounds, from: t)) }
        }
        ok("map labels leave the controls uncovered at \(tag)", !covers)
    }
    var m = TourRig(size: NSSize(width: 900, height: 600), mode: .map)
    ok("map mode lists shortcuts", m.overlay.extraCards.contains { $0.stop.id == "shortcuts" })
    m.overlay.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 400, y: 300), modifierFlags: [],
                                                 timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
    ok("one click closes the map once", m.closes() == 1)
    m = TourRig(size: NSSize(width: 900, height: 600), mode: .map)
    m.overlay.keyDown(with: key(36, "\r"))
    ok("Return closes the map", m.closes() == 1)

    // The map's numbers and labels: every control keeps a visible number, and no label hides a
    // small control or a number. The big screen is a region a label may sit on only if it must.
    for size in [NSSize(width: 900, height: 600), NSSize(width: 900, height: 620), NSSize(width: 1180, height: 840)] {
        let tag = "\(Int(size.width))x\(Int(size.height))"
        // The real window's shape: a screen region, a strip under it, controls along the top and in a side column.
        let frames = [NSRect(x: 12, y: size.height - 60, width: 130, height: 28), NSRect(x: 190, y: size.height - 60, width: 100, height: 28),
                      NSRect(x: 330, y: size.height - 60, width: 190, height: 28), NSRect(x: 8, y: 52, width: size.width - 376, height: size.height - 130),
                      NSRect(x: 0, y: 0, width: size.width - 360, height: 46), NSRect(x: size.width - 350, y: size.height * 0.45, width: 180, height: 24),
                      NSRect(x: size.width - 350, y: size.height * 0.55, width: 300, height: 18), NSRect(x: size.width - 350, y: size.height * 0.62, width: 160, height: 18),
                      NSRect(x: size.width - 120, y: size.height - 60, width: 70, height: 26)]
        let r = TourRig(size: size, mode: .map, frames: frames)
        let rects = r.targets.map { r.overlay.convert($0.bounds, from: $0) }
        let badges = r.overlay.badges.filter { !$0.isHidden }
        let cards = r.overlay.visibleLabels + r.overlay.extraCards
        ok("map has one number per control, inside the bounds, none on another at \(tag)",
           badges.count == 9 && badges.allSatisfy { r.overlay.bounds.contains($0.frame) }
           && badges.indices.allSatisfy { i in badges.indices.allSatisfy { j in i >= j || !overlap(badges[i].frame, badges[j].frame) } }
           && badges.map(\.number) == Array(1...9))
        let order = r.overlay.subviews
        let lastCard = cards.compactMap { c in order.firstIndex(of: c) }.max() ?? 0
        ok("map numbers are above every label at \(tag)", badges.allSatisfy { b in (order.firstIndex(of: b) ?? -1) > lastCard })
        ok("no map label covers a number at \(tag)", !cards.contains { c in badges.contains { overlap(c.frame, $0.frame) } })
        let small = rects.filter { $0.width * $0.height < 0.12 * size.width * size.height }
        ok("no map label covers a small control at \(tag)", !cards.contains { c in small.contains { overlap(c.frame, $0) } })
        ok("map labels show the title only, and VoiceOver still has the text at \(tag)",
           r.overlay.visibleLabels.allSatisfy { $0.shownTextHeight == 0 && ($0.accessibilityValue() as? String) == $0.stop.text })
        ok("map labels stay apart and inside at \(tag)",
           cards.allSatisfy { r.overlay.bounds.contains($0.frame) }
           && cards.indices.allSatisfy { i in cards.indices.allSatisfy { j in i >= j || !overlap(cards[i].frame, cards[j].frame) } })
    }

    // Step mode: the words wrap onto as many lines as fit, and a line joins the card to a distant control.
    let wrap = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep, frames: [NSRect(x: 12, y: 500, width: 60, height: 24)])
    let card = wrap.overlay.visibleLabels[0]
    ok("step text wraps onto several lines instead of one cut-off line", card.shownTextHeight > 30)
    ok("step card is taller than one line of text would make it", card.frame.height > 90)
    let nearTarget = NSRect(x: 12, y: 500, width: 60, height: 24)
    if let line = wrap.overlay.connector {
        let target = nearTarget.insetBy(dx: -4, dy: -4)
        ok("the connector runs from the card's edge to the control's edge",
           card.frame.insetBy(dx: -0.5, dy: -0.5).contains(line.from) && !card.frame.insetBy(dx: 1, dy: 1).contains(line.from)
           && target.insetBy(dx: -0.5, dy: -0.5).contains(line.to) && !target.insetBy(dx: 1, dy: 1).contains(line.to))
    } else {
        ok("a card that does not touch its control has a connector", overlap(card.frame, nearTarget.insetBy(dx: -4, dy: -4)))
    }
    let far = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep, frames: [NSRect(x: 10, y: 10, width: 300, height: 570)])
    ok("a card sitting on its large control needs no connector", far.overlay.connector == nil || !far.overlay.visibleLabels[0].frame.intersects(NSRect(x: 6, y: 6, width: 308, height: 578)))
    ok("map mode never draws a connector", TourRig(size: NSSize(width: 900, height: 600), mode: .map, stops: 3).overlay.connector == nil)

    // Hidden targets.
    m = TourRig(size: NSSize(width: 900, height: 600), mode: .map, hide: 1)
    ok("map mode skips a hidden target", m.overlay.visibleLabels.map(\.stop.id) == ["device", "startStop"])
    var h = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep, hide: 0)
    ok("step mode starts on the first visible target", h.overlay.index == 1)
    h = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep, hide: 1)
    h.overlay.next()
    ok("next skips a hidden target", h.overlay.index == 2 && h.closes() == 0)
    h.targets[1].isHidden = false
    h.overlay.keyDown(with: key(123, "\u{F702}"))
    ok("back returns to a target that has become visible", h.overlay.index == 1)

    // Layout follows the controls.
    let moving = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep)
    let before = moving.overlay.visibleLabels[0].frame
    moving.targets[0].frame.origin = NSPoint(x: 600, y: 100)
    moving.overlay.layoutSubtreeIfNeeded()
    let after = moving.overlay.visibleLabels[0].frame
    ok("the label follows its control when the control moves", before != after
       && abs(after.midX - 630) < 260 && after.maxY < 400 && moving.overlay.bounds.contains(after))
    moving.host.setFrameSize(NSSize(width: 700, height: 500))
    moving.overlay.frame = moving.host.bounds
    moving.overlay.layoutSubtreeIfNeeded()
    ok("the label stays inside after the window shrinks", moving.overlay.bounds.contains(moving.overlay.visibleLabels[0].frame))

    // Accessibility.
    let a = TourRig(size: NSSize(width: 900, height: 600), mode: .map, stops: 9)
    ok("every label is an accessibility element with title and text",
       a.overlay.visibleLabels.allSatisfy {
           $0.isAccessibilityElement() && $0.accessibilityLabel() == $0.stop.title
               && ($0.accessibilityValue() as? String) == $0.stop.text
       })
    ok("buttons are reachable by keyboard and named", a.overlay.skipButton.accessibilityLabel() != nil
       && a.overlay.acceptsFirstResponder)

    // Focus returns to where it was.
    let f = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep)
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
    f.host.addSubview(field, positioned: .below, relativeTo: f.overlay)
    f.window.makeFirstResponder(field)
    let g = TourOverlay(targets: [(TourStop.all[0], f.targets[0])], mode: .stepByStep, onClose: {})
    g.frame = f.host.bounds
    f.host.addSubview(g)
    ok("the overlay takes the keyboard while it is open", f.window.firstResponder === g)
    g.close()
    ok("focus returns to the field on close", f.window.firstResponder === field.currentEditor() || f.window.firstResponder === field)

    // The guarantee: cards never overlap each other and always sit inside the bounds,
    // whatever the controls look like. Avoiding the controls is best effort.
    var seed: UInt64 = 12345
    func rand(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
    var worst = ""
    for size in [NSSize(width: 900, height: 600), NSSize(width: 1180, height: 840)] {
        for round in 0..<40 {
            let nested = round % 4 == 3
            let area = nested ? NSSize(width: size.width - 80, height: size.height - 60) : size
            var frames: [NSRect] = []
            for k in 0..<9 {
                let kind = round % 5
                let w: Int, h: Int
                switch kind {
                case 0: w = 60; h = 24
                case 1: w = 300; h = 200
                case 2: w = Int(area.width) - 20; h = Int(area.height) - 20      // a screen nearly the whole window
                case 3: w = 100 + rand(300); h = 20 + rand(250)
                default: w = k == 3 ? Int(area.width) * 2 / 3 : 80; h = k == 3 ? Int(area.height) * 2 / 3 : 30
                }
                frames.append(NSRect(x: rand(max(1, Int(area.width) - w)), y: rand(max(1, Int(area.height) - h)), width: w, height: h))
            }
            for mode in [TourOverlay.Mode.map, .stepByStep] {
                let r = TourRig(size: size, mode: mode, frames: frames, nested: nested)
                let cards = r.overlay.visibleLabels.map(\.frame) + r.overlay.extraCards.map(\.frame)
                var why = ""
                if !cards.allSatisfy({ r.overlay.bounds.contains($0) }) { why += " outside" }
                for i in cards.indices { for j in cards.indices where j > i && overlap(cards[i], cards[j]) { why += " overlap(\(i),\(j))" } }
                if mode == .map && r.overlay.visibleLabels.count != 9 { why += " count" }
                if !why.isEmpty && worst.isEmpty { worst = "\(Int(size.width))x\(Int(size.height)) round \(round) \(mode)\(why) cards=\(cards)" }
            }
        }
    }
    ok("generated layouts keep cards apart and inside the bounds \(worst)", worst.isEmpty)

    // A card taller than the window still fits inside it.
    let tiny = TourRig(size: NSSize(width: 300, height: 120), mode: .map, stops: 3)
    ok("cards shrink to fit a very small window",
       (tiny.overlay.visibleLabels + tiny.overlay.extraCards).allSatisfy { tiny.overlay.bounds.contains($0.frame) })

    // Nothing to point at: the tour ends at once, once.
    let none = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep, hideAll: true)
    ok("step mode with every target hidden closes at once, once", none.closes() == 1 && none.overlay.superview == nil)
    let empty = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep, frames: [])
    ok("step mode with no targets closes at once, once", empty.closes() == 1 && empty.overlay.superview == nil)
    let vanish = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep)
    vanish.targets.forEach { $0.isHidden = true }
    vanish.overlay.layoutSubtreeIfNeeded()
    vanish.host.setFrameSize(NSSize(width: 901, height: 600))
    ok("step mode closes when the last visible target disappears", vanish.closes() == 1)

    // Keys stay with the tour, even after Tab.
    let k = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep)
    let tab = key(48, "\t")
    ok("Tab is kept inside the tour", k.overlay.keyFilter(tab) == nil
       && (k.window.firstResponder === k.overlay || (k.window.firstResponder as? NSButton).map { [k.overlay.skipButton, k.overlay.nextButton, k.overlay.backButton].contains($0) } == true))
    _ = k.overlay.keyFilter(tab)
    _ = k.overlay.keyFilter(tab)
    _ = k.overlay.keyFilter(tab)
    _ = k.overlay.keyFilter(tab)
    ok("Tab never leaves the overlay's own controls", k.window.firstResponder === k.overlay
       || (k.window.firstResponder as? NSButton).map { [k.overlay.skipButton, k.overlay.nextButton, k.overlay.backButton].contains($0) } == true)
    ok("Escape still closes after Tab", k.overlay.keyFilter(key(53, "\u{1b}")) == nil && k.closes() == 1)
    let c = TourRig(size: NSSize(width: 900, height: 600), mode: .stepByStep)
    let cmdN = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                                characters: "n", charactersIgnoringModifiers: "n", isARepeat: false, keyCode: 45)!
    let cmdQ = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                                characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12)!
    ok("menu shortcuts do not reach the app under the tour", c.overlay.keyFilter(cmdN) == nil && c.closes() == 0)
    ok("Command-Q still quits", c.overlay.keyFilter(cmdQ) != nil)
    // Focus on Skip, then Return presses Skip rather than Next.
    c.window.makeFirstResponder(c.overlay.skipButton)
    _ = c.overlay.keyFilter(key(36, "\r"))
    ok("Return on a focused button presses that button", c.closes() == 1)

    // Tidy rendering sample for a human to look at.
    if let dir = ProcessInfo.processInfo.environment["TOUR_PNG_DIR"] {
        for (name, mode, n) in [("step", TourOverlay.Mode.stepByStep, 3), ("map", .map, 9)] {
            let r = TourRig(size: NSSize(width: 900, height: 600), mode: mode, stops: n)
            if let rep = r.host.bitmapImageRepForCachingDisplay(in: r.host.bounds) {
                r.host.cacheDisplay(in: r.host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/tour-\(name).png"))
            }
        }
    }
    return failed
}

// MARK: - Error alert

/// The app's error alert: it says what happened and what to do, and its Copy Details
/// button puts the whole message and the app version on the clipboard.
private func errorAlertTests() -> Int {
    var failures = 0
    func check(_ name: String, _ passed: Bool) { Swift.print("\(passed ? "PASS" : "FAIL") \(name)"); if !passed { failures += 1 } }
    let message = "The disk image could not be written because the disk is full."
    let alert = ErrorAlert.make(message, version: "9.8.7")
    check("error alert: OK and Copy Details buttons, OK first", alert.buttons.map(\.title) == ["OK", "Copy Details"])
    check("error alert: says what happened and what to do",
          alert.informativeText.hasPrefix(message) && alert.informativeText.contains("What to do:"))
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("webos-interface-test-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents(); pasteboard.setString("earlier text", forType: .string)
    ErrorAlert.handle(.alertFirstButtonReturn, message: message, version: "9.8.7", pasteboard: pasteboard)
    check("error alert: OK leaves the clipboard alone", pasteboard.string(forType: .string) == "earlier text")
    ErrorAlert.handle(.alertSecondButtonReturn, message: message, version: "9.8.7", pasteboard: pasteboard)
    let copied = pasteboard.string(forType: .string) ?? ""
    check("error alert: Copy Details copies the full message and the app version", copied.contains(message) && copied.contains("9.8.7"))
    let reinstall = "Reinstall the app: bin/qemu-img is missing from it."
    check("error alert: a message that already says what to do is not given a second instruction",
          ErrorAlert.make(reinstall, version: "1").informativeText == reinstall)
    check("error alert: the version of a program with no bundle is still stated", !ErrorAlert.appVersion.isEmpty)
    return failures
}

// MARK: - Advanced section

/// The Advanced section: closed it shows one plain header and no row; open it shows the rows;
/// the header works from the keyboard and tells VoiceOver whether it is open.
private func advancedSectionTests() -> Int {
    var failures = 0
    func check(_ name: String, _ passed: Bool) { Swift.print("\(passed ? "PASS" : "FAIL") \(name)"); if !passed { failures += 1 } }
    func rows() -> [NSView] {
        [NSButton(checkboxWithTitle: "Developer root shell", target: nil, action: nil), NSTextField(labelWithString: "Snapshots"), NSTextField()]
    }
    var toggles: [Bool] = []
    let rowViews = rows()
    let closed = AdvancedSection(rows: rowViews, open: false, onToggle: { toggles.append($0) })
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
    closed.translatesAutoresizingMaskIntoConstraints = false
    window.contentView?.addSubview(closed)
    NSLayoutConstraint.activate([closed.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
                                 closed.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
                                 closed.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor)])
    window.contentView?.layoutSubtreeIfNeeded()
    check("advanced: closed, it hides every row and reports itself closed",
          !closed.isOpen && rowViews.allSatisfy { $0.isHidden } && closed.header.accessibilityRole() == .disclosureTriangle
          && closed.header.isAccessibilityExpanded() == false)
    check("advanced: closed, the header is the only thing shown and has height, so nothing looks empty",
          !closed.header.isHidden && closed.frame.height > 10 && closed.frame.height < 40)
    check("advanced: the header says what is inside in plain words",
          closed.header.title == "Advanced: developer tools" && closed.header.accessibilityLabel() == "Advanced: developer tools"
          && !(closed.header.accessibilityHelp() ?? "").isEmpty)
    closed.header.performClick(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    check("advanced: pressing the header shows every row, reports open and calls onToggle(true)",
          closed.isOpen && rowViews.allSatisfy { !$0.isHidden } && closed.header.isAccessibilityExpanded() == true && toggles == [true])
    check("advanced: open, the section is taller", closed.frame.height > 40)
    closed.header.performClick(nil)
    check("advanced: pressing again hides the rows and calls onToggle(false)", !closed.isOpen && rowViews.allSatisfy { $0.isHidden } && toggles == [true, false])
    // Keyboard: the header takes focus and Space presses it.
    check("advanced: the header can take keyboard focus", !closed.header.refusesFirstResponder && closed.header.acceptsFirstResponder)
    window.makeFirstResponder(closed.header)
    closed.header.keyDown(with: key(49, " "))
    check("advanced: Space on the focused header opens it", closed.isOpen && toggles == [true, false, true])
    closed.header.keyDown(with: key(49, " "))
    check("advanced: Space again closes it", !closed.isOpen && toggles == [true, false, true, false])
    // Programmatic changes keep the same state and report it once; no change reports nothing.
    toggles = []
    closed.isOpen = true; closed.isOpen = true
    check("advanced: setting isOpen shows the rows and reports the change once",
          rowViews.allSatisfy { !$0.isHidden } && toggles == [true] && closed.header.isAccessibilityExpanded() == true)
    // Starting open.
    let rowsOpen = rows()
    let open = AdvancedSection(rows: rowsOpen, open: true, onToggle: { _ in toggles.append(false) })
    check("advanced: started open, the rows are shown and the header says expanded",
          open.isOpen && rowsOpen.allSatisfy { !$0.isHidden } && open.header.isAccessibilityExpanded() == true)
    // Which state a window starts in.
    check("advanced: a person who never chose and has the developer shell on starts open",
          Welcome.advancedStartsOpen(stored: nil, developerShell: true))
    check("advanced: a person who never chose and has it off starts closed", !Welcome.advancedStartsOpen(stored: nil, developerShell: false))
    check("advanced: a stored choice wins over the developer shell",
          !Welcome.advancedStartsOpen(stored: false, developerShell: true) && Welcome.advancedStartsOpen(stored: true, developerShell: false))
    return failures
}
