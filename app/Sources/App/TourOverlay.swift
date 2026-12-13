// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// A card that holds one stop's words. It is one accessibility element: the
/// title is its label and the text is its value.
final class TourCard: NSView {
    let stop: TourStop
    private let titleField: NSTextField
    private let textField: NSTextField
    private let padding: CGFloat = 12

    /// Extra room under the words, for controls the overlay puts there.
    var reservedHeight: CGFloat = 0

    /// A number shown before the title, matching the one drawn at the control (map mode).
    /// VoiceOver still hears the plain title.
    var badge: Int? {
        didSet { titleField.stringValue = badge.map { "\($0). \(stop.title)" } ?? stop.title; needsLayout = true }
    }

    /// The map shows only the title, in a small label; the text stays for VoiceOver and the step tour.
    var compact = false {
        didSet { textField.isHidden = compact; needsLayout = true }
    }
    /// Height of the text as drawn now (0 when it is not shown).
    var shownTextHeight: CGFloat { textField.isHidden ? 0 : textField.frame.height }

    init(stop: TourStop) {
        self.stop = stop
        titleField = NSTextField(wrappingLabelWithString: stop.title)
        textField = NSTextField(wrappingLabelWithString: stop.text)
        super.init(frame: .zero)
        titleField.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        titleField.textColor = .labelColor
        textField.font = .systemFont(ofSize: NSFont.systemFontSize)
        textField.textColor = .secondaryLabelColor
        // Wraps onto as many lines as the card has room for; only the last visible line is cut with an ellipsis.
        // (Truncating the tail without wrapping would show one line and hide the rest.)
        textField.lineBreakMode = .byWordWrapping
        textField.cell?.truncatesLastVisibleLine = true
        for field in [titleField, textField] {
            field.isSelectable = false
            field.setAccessibilityElement(false)
            addSubview(field)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(stop.title)
        setAccessibilityValue(stop.text)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func wordSizes(width: CGFloat) -> (title: NSSize, text: NSSize) {
        let inner = max(40, width - 2 * padding)
        let room = NSRect(x: 0, y: 0, width: inner, height: 10_000)
        return (titleField.cell!.cellSize(forBounds: room), textField.cell!.cellSize(forBounds: room))
    }

    /// The size the words need at this width. A card never asks for more than
    /// `maxHeight`; if the words need more, the text is cut short with an ellipsis
    /// on screen (VoiceOver still reads all of it, from the accessibility value).
    func fit(width: CGFloat, maxHeight: CGFloat = .greatestFiniteMagnitude) -> NSSize {
        if compact {
            // Just the title, as wide as it needs and no wider.
            let one = titleField.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 10_000)).width
            let w = min(width, ceil(one) + 2 * padding + 2)
            let t = wordSizes(width: w).title
            return NSSize(width: w, height: min(ceil(2 * padding + t.height - 4), maxHeight))
        }
        let s = wordSizes(width: width)
        let natural = ceil(padding + s.title.height + 4 + s.text.height + padding + reservedHeight)
        return NSSize(width: width, height: min(natural, maxHeight))
    }

    override func layout() {
        super.layout()
        let s = wordSizes(width: bounds.width)
        let inner = max(40, bounds.width - 2 * padding)
        if compact {
            titleField.frame = NSRect(x: padding, y: (bounds.height - s.title.height) / 2, width: inner, height: s.title.height)
            textField.isHidden = true
            return
        }
        let y = bounds.height - padding - s.title.height
        titleField.frame = NSRect(x: padding, y: y, width: inner, height: s.title.height)
        // Room left for the text once the title and the reserved strip are accounted for.
        let room = max(0, y - 4 - padding - reservedHeight)
        let textHeight = min(s.text.height, room)
        textField.frame = NSRect(x: padding, y: y - 4 - textHeight, width: inner, height: textHeight)
        textField.isHidden = textHeight < 1
    }

    override func draw(_ dirtyRect: NSRect) {
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        (highContrast ? NSColor.labelColor : NSColor.separatorColor).setStroke()
        shape.lineWidth = highContrast ? 2 : 1
        shape.stroke()
    }
}

/// The number drawn on a control in the map. It is a view of its own, added above every card, so
/// nothing can cover it. VoiceOver reads the card, not the number.
final class TourBadge: NSView {
    static let side: CGFloat = 20
    var number = 0 { didSet { needsDisplay = true } }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.blended(withFraction: 0.35, of: .black)?.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        NSColor.white.setStroke()
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75)); ring.lineWidth = 1.5; ring.stroke()
        let text = NSAttributedString(string: "\(number)", attributes: [.font: NSFont.boldSystemFont(ofSize: 11), .foregroundColor: NSColor.white])
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}

/// Points at the controls of a window. One component, two modes:
/// * `stepByStep` shows one stop at a time, with Back, Next and Skip.
/// * `map` shows every stop at once, with a short list of shortcuts, and closes
///   on any click.
/// Contract for the caller: add the overlay to a view above the targets and give
/// it that view's bounds. `onClose` is called exactly once, however the tour ends
/// (Return on the last stop, Escape, Skip or Close, a click in map mode, or
/// `close()`), and the overlay has removed itself by then. If step mode has
/// nothing to show (no targets, or all hidden) it ends the same way as soon as it
/// is added to a window, so the caller must be ready for `onClose` right after
/// adding it. Nothing needs animation, the keyboard drives everything, and every card is a
/// VoiceOver element.
final class TourOverlay: NSView {
    enum Mode { case stepByStep, map }

    private let targets: [(stop: TourStop, view: NSView)]
    private let mode: Mode
    private let onClose: () -> Void
    private(set) var index: Int = 0
    private var closed = false
    private var cards: [TourCard] = []
    /// Map mode: one numbered badge per control, above every card.
    private(set) var badges: [TourBadge] = []
    private let shortcutsCard = TourCard(stop: TourStop(id: "shortcuts", title: "Shortcuts", text: TourOverlay.shortcutText))
    private let hintLabel = NSTextField(labelWithString: "")
    private var previousResponder: NSResponder?
    private var observers: [NSObjectProtocol] = []
    private var keyMonitor: Any?

    let skipButton: NSButton
    let nextButton: NSButton
    let backButton: NSButton

    static let shortcutText = [
        "\u{2318}N  New Device", "\u{2318}\u{21A9}  Start", "\u{2318}.  Stop", "\u{2318}R  Restart",
        "\u{2325}\u{2318}S  Quick Save", "\u{2325}\u{2318}R  Quick Resume", "\u{2318}S  Screenshot", "\u{2318}F  Fullscreen",
    ].joined(separator: "\n")

    /// Cards on screen now (step mode: the current stop; map mode: every visible one).
    var visibleLabels: [TourCard] { cards.filter { !$0.isHidden } }
    /// Cards that are not about a control, such as the shortcut list.
    var extraCards: [TourCard] { mode == .map ? [shortcutsCard] : [] }

    init(targets: [(TourStop, NSView)], mode: Mode, onClose: @escaping () -> Void) {
        self.targets = targets.map { (stop: $0.0, view: $0.1) }
        self.mode = mode
        self.onClose = onClose
        skipButton = NSButton(title: mode == .map ? "Close" : "Skip", target: nil, action: nil)
        nextButton = NSButton(title: "Next", target: nil, action: nil)
        backButton = NSButton(title: "Back", target: nil, action: nil)
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(mode == .map ? "Where things are" : "Tour")
        for (stop, _) in self.targets {
            let card = TourCard(stop: stop)
            card.isHidden = true
            cards.append(card)
            addSubview(card)
        }
        for b in [skipButton, nextButton, backButton] {
            b.target = self
            b.bezelStyle = .rounded
            b.setAccessibilityLabel(b.title)
        }
        skipButton.action = #selector(skipPressed)
        nextButton.action = #selector(nextPressed)
        backButton.action = #selector(backPressed)
        hintLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.setAccessibilityElement(false)
        if mode == .map {
            shortcutsCard.reservedHeight = 62
            addSubview(shortcutsCard)
            shortcutsCard.addSubview(skipButton)
            hintLabel.stringValue = "Click anywhere or press Esc to close."
            shortcutsCard.addSubview(hintLabel)
            setAccessibilityChildren(cards + [shortcutsCard])
        } else {
            addSubview(skipButton)
            addSubview(nextButton)
            addSubview(backButton)
            setAccessibilityChildren(cards + [backButton, nextButton, skipButton])
        }
        if mode == .map {
            cards.forEach { $0.compact = true }
            // Added last, so that they are above everything else.
            for _ in self.targets { let badge = TourBadge(); badges.append(badge); addSubview(badge) }
        }
        index = firstVisible(from: 0, step: 1) ?? 0
        refreshVisibility()
        watchTargets()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    // MARK: Stepping

    private func isVisible(_ i: Int) -> Bool {
        let v = targets[i].view
        return !v.isHiddenOrHasHiddenAncestor && v.bounds.width > 0 && v.bounds.height > 0
    }

    private func firstVisible(from start: Int, step: Int) -> Int? {
        var i = start
        while i >= 0 && i < targets.count {
            if isVisible(i) { return i }
            i += step
        }
        return nil
    }

    /// Moves to the next stop that is on screen; after the last one, closes.
    func next() {
        guard !closed else { return }
        if mode == .map { close(); return }
        guard let n = firstVisible(from: index + 1, step: 1) else { close(); return }
        index = n
        refreshVisibility()
        announce()
    }

    func back() {
        guard !closed, mode == .stepByStep, let p = firstVisible(from: index - 1, step: -1) else { return }
        index = p
        refreshVisibility()
        announce()
    }

    func close() {
        guard !closed else { return }
        closed = true
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        let window = self.window
        let restore = previousResponder
        removeFromSuperview()
        if let window {
            if let view = restore as? NSView, view.window === window {
                window.makeFirstResponder(view)
            } else {
                window.makeFirstResponder(nil)
            }
        }
        onClose()
    }

    @objc private func skipPressed() { close() }
    @objc private func nextPressed() { next() }
    @objc private func backPressed() { back() }

    private func announce() {
        guard mode == .stepByStep, cards.indices.contains(index) else { return }
        let stop = targets[index].stop
        NSAccessibility.post(element: cards[index], notification: .layoutChanged)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "\(stop.title). \(stop.text)",
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func refreshVisibility() {
        for (i, card) in cards.enumerated() {
            card.isHidden = mode == .stepByStep ? i != index || !isVisible(i) : !isVisible(i)
        }
        if mode == .map {
            for (i, card) in cards.enumerated() { card.badge = isVisible(i) ? number(of: i) : nil }
            for (i, badge) in badges.enumerated() { badge.isHidden = !isVisible(i); badge.number = number(of: i) }
        }
        if mode == .stepByStep {
            let isLast = firstVisible(from: index + 1, step: 1) == nil
            nextButton.title = isLast ? "Done" : "Next"
            nextButton.setAccessibilityLabel(nextButton.title)
            backButton.isEnabled = firstVisible(from: index - 1, step: -1) != nil
        }
        needsLayout = true
        needsDisplay = true
    }

    // MARK: Keyboard and mouse

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !closed else { return }
        // A text field edits through a shared field editor that goes away when focus
        // leaves, so remember the field itself.
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            previousResponder = field
        } else {
            previousResponder = window.firstResponder
        }
        window.makeFirstResponder(self)
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                return self.keyFilter(event)
            }
        }
        // Nothing to point at (no device, every control hidden): end the tour now.
        if mode == .stepByStep, firstVisible(from: 0, step: 1) == nil { close(); return }
        announce()
    }

    override func keyDown(with event: NSEvent) { _ = keyFilter(event) }

    /// The overlay owns the keyboard while it is open. A local monitor (installed
    /// when it joins a window, removed on close) sends every key press for this
    /// window here first, so Tab cannot walk into the dimmed controls and menu
    /// shortcuts cannot act on the app underneath. Returns nil when the tour took
    /// the event. Quit, Hide and Minimise are left alone.
    func keyFilter(_ event: NSEvent) -> NSEvent? {
        guard !closed else { return event }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) {
            return ["q", "h", "m"].contains(event.charactersIgnoringModifiers?.lowercased() ?? "") ? event : nil
        }
        let pressed = ownButtons.first { window?.firstResponder === $0 }
        switch event.keyCode {
        case 53: close()                                              // Escape
        case 48: moveFocus(forward: !event.modifierFlags.contains(.shift))  // Tab
        case 36, 76: if let pressed { pressed.performClick(nil) } else { next() }  // Return, Enter
        case 49: pressed?.performClick(nil)                           // Space
        case 124, 125: if mode == .stepByStep { next() }              // Right, Down
        case 123, 126: back()                                         // Left, Up
        default: break
        }
        return nil
    }

    private var ownButtons: [NSButton] {
        (mode == .map ? [skipButton] : [backButton, nextButton, skipButton]).filter { $0.isEnabled && !$0.isHidden }
    }

    /// Tab goes round the overlay and its own buttons only.
    private func moveFocus(forward: Bool) {
        guard let window else { return }
        let ring: [NSResponder] = [self] + ownButtons
        let at = ring.firstIndex { $0 === window.firstResponder } ?? 0
        let to = (at + (forward ? 1 : ring.count - 1)) % ring.count
        window.makeFirstResponder(ring[to])
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func mouseDown(with event: NSEvent) {
        // The overlay swallows clicks so nothing underneath is pressed by mistake.
        if mode == .map { close() }
    }

    // MARK: Layout

    /// Watches each control and everything above it, so a move, a resize or a
    /// scroll leaves no label stranded.
    private func watchTargets() {
        var seen = Set<ObjectIdentifier>()
        for (_, view) in targets {
            var v: NSView? = view
            while let current = v {
                if seen.insert(ObjectIdentifier(current)).inserted {
                    current.postsFrameChangedNotifications = true
                    current.postsBoundsChangedNotifications = true
                    for name in [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification] {
                        observers.append(NotificationCenter.default.addObserver(forName: name, object: current, queue: .main) {
                            [weak self] _ in self?.relayout()
                        })
                    }
                }
                v = current.superview
            }
        }
    }

    /// Where stop `i` comes among the stops that can be seen: 1, 2, 3 …
    private func number(of i: Int) -> Int { targets.indices.filter(isVisible).firstIndex(of: i).map { $0 + 1 } ?? 0 }

    private func relayout() {
        guard !closed else { return }
        if mode == .stepByStep, !isVisible(index) {
            guard let n = firstVisible(from: index, step: 1) ?? firstVisible(from: index, step: -1) else {
                close()
                return
            }
            index = n
        }
        refreshVisibility()
        layoutSubtreeIfNeeded()
    }

    private let margin: CGFloat = 12
    private let gap: CGFloat = 8

    private func targetRect(_ i: Int) -> NSRect {
        convert(targets[i].view.bounds, from: targets[i].view).insetBy(dx: -4, dy: -4)
    }

    private var spotlights: [NSRect] {
        targets.indices.filter { isVisible($0) && (mode == .map || $0 == index) }.map(targetRect)
    }

    /// A control this large (the phone screen) is a region rather than a control; in the map a small
    /// label may sit on it when there is no room anywhere else, never on a small control.
    private func isRegion(_ rect: NSRect) -> Bool { rect.width * rect.height > 0.12 * bounds.width * bounds.height }

    /// The map: a number on every control, and one small label per control and the shortcut list
    /// placed where they hide no control and no number. Labels first try to avoid every button and
    /// field, named or not; then the same but letting the large screen region be covered (a crowded
    /// window gives up the screen before it hides a control); then only the named controls; if there is no
    /// room, only the large screen region may be covered; as a last resort (a
    /// window far smaller than the real one) they keep off the numbers and each other, and
    /// the numbers always stay visible, so every control is still named.
    private func layoutMap(in limit: NSRect) {
        var numbers: [NSRect] = []
        for i in targets.indices {
            guard isVisible(i) else { badges[i].isHidden = true; continue }
            let hole = targetRect(i)
            var r = NSRect(x: hole.minX - TourBadge.side / 2, y: hole.maxY - TourBadge.side / 2, width: TourBadge.side, height: TourBadge.side)
            func clamped(_ r: NSRect) -> NSRect {
                var r = r
                r.origin.x = min(max(r.minX, bounds.minX + 2), bounds.maxX - TourBadge.side - 2)
                r.origin.y = min(max(r.minY, bounds.minY + 2), bounds.maxY - TourBadge.side - 2)
                return r
            }
            r = clamped(r)
            // Two numbers never sit on each other.
            var tries = 0
            while numbers.contains(where: { overlapping($0, r) }) && tries < 12 { r.origin.x += TourBadge.side + 2; r = clamped(r); tries += 1 }
            badges[i].frame = r; badges[i].isHidden = false
            numbers.append(r)
        }
        let holes = targets.indices.filter(isVisible).map(targetRect)
        let small = holes.filter { !isRegion($0) }
        // Buttons and fields the tour does not name are kept clear too, while there is room.
        var others: [NSRect] = []
        func collect(_ view: NSView) {
            for child in view.subviews where child !== self && !child.isHidden {
                if child is NSButton || child is NSPopUpButton || (child as? NSTextField)?.isEditable == true {
                    others.append(convert(child.bounds, from: child))
                }
                collect(child)
            }
        }
        if let root = superview { collect(root) }
        let shortcutSize = shortcutsCard.fit(width: min(240, limit.width), maxHeight: limit.height)
        let corner = NSRect(x: limit.maxX - 1, y: limit.minY, width: 1, height: 1)
        /// The nearest room for a label, trying the strictest keep-clear rule first.
        func put(_ size: NSSize, near target: NSRect, _ taken: [NSRect]) -> NSRect? {
            for obstacles in [taken + holes + others, taken + small + others, taken + holes, taken + small, taken] {
                if let spot = find(size, near: target, within: limit, avoiding: obstacles) { return spot }
            }
            return nil
        }
        /// One way of placing everything. The shortcut list is the big one, so it normally goes last, in
        /// what room is left; if that leaves it no room at all, it goes first and the small labels
        /// work around it.
        func arrange(shortcutsFirst: Bool) -> (shortcuts: NSRect?, labels: [Int: NSRect], complete: Bool) {
            var taken = numbers.map { $0.insetBy(dx: -2, dy: -2) }
            var labels: [Int: NSRect] = [:], shortcuts: NSRect?, complete = true
            func placeShortcuts() {
                if let r = put(shortcutSize, near: corner, taken) { shortcuts = r; taken.append(r.insetBy(dx: -4, dy: -4)) } else { complete = false }
            }
            if shortcutsFirst { placeShortcuts() }
            for i in targets.indices where cards.indices.contains(i) && !cards[i].isHidden {
                let size = cards[i].fit(width: 260, maxHeight: limit.height)
                if let r = put(size, near: targetRect(i), taken) { labels[i] = r; taken.append(r.insetBy(dx: -4, dy: -4)) }
                else { labels[i] = NSRect(origin: limit.origin, size: size); complete = false }
            }
            if !shortcutsFirst { placeShortcuts() }
            return (shortcuts, labels, complete)
        }
        var plan = arrange(shortcutsFirst: false)
        /// Whether the shortcut list sits on the phone screen or another large region.
        func onRegion(_ plan: (shortcuts: NSRect?, labels: [Int: NSRect], complete: Bool)) -> Bool {
            plan.shortcuts.map { list in holes.contains { isRegion($0) && list.intersects($0) } } ?? false
        }
        if !plan.complete {
            plan = arrange(shortcutsFirst: true)
        } else if onRegion(plan) {
            // The labels took the free room beside the controls; if the list can have it first, it stays off the screen.
            let first = arrange(shortcutsFirst: true)
            if first.complete && !onRegion(first) { plan = first }
        }
        for (i, frame) in plan.labels { cards[i].reservedHeight = 0; cards[i].frame = frame; cards[i].needsLayout = true }
        let frame = plan.shortcuts ?? NSRect(origin: limit.origin, size: shortcutSize)
        shortcutsCard.frame = frame
        skipButton.sizeToFit()
        skipButton.frame.origin = NSPoint(x: 12, y: 8)
        hintLabel.sizeToFit()
        hintLabel.frame = NSRect(x: 12, y: skipButton.frame.maxY + 8, width: max(0, frame.width - 24), height: hintLabel.frame.height)
        hintLabel.lineBreakMode = .byTruncatingTail
        shortcutsCard.needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let limit = bounds.insetBy(dx: margin, dy: margin)
        guard limit.width > 80, limit.height > 40 else { return }
        if mode == .map { layoutMap(in: limit); return }
        var taken: [NSRect] = []

        // Controls are obstacles only as far as there is room: see `place`.
        let controls = targets.indices.filter(isVisible).map(targetRect)
        let order = [index]
        for i in order where cards.indices.contains(i) && !cards[i].isHidden {
            let card = cards[i]
            card.reservedHeight = 44
            let own = targetRect(i)
            let frame = place(card, near: own, within: limit, controls: controls.filter { $0 != own }, cards: taken)
            card.frame = frame
            card.needsLayout = true
            taken.append(frame)
            layoutStepButtons(in: frame)
        }
        needsDisplay = true
    }

    private func layoutStepButtons(in frame: NSRect) {
        for b in [skipButton, nextButton, backButton] { b.sizeToFit() }
        let y = frame.minY + 10
        nextButton.frame.origin = NSPoint(x: frame.maxX - 12 - nextButton.frame.width, y: y)
        backButton.frame.origin = NSPoint(x: nextButton.frame.minX - 6 - backButton.frame.width, y: y)
        skipButton.frame.origin = NSPoint(x: frame.minX + 12, y: y)
    }

    private func overlapping(_ a: NSRect, _ b: NSRect) -> Bool {
        a.intersects(b) && !a.intersection(b).isEmpty
    }

    /// Finds a spot for a card. The guarantee: a card is always fully inside the
    /// bounds and never overlaps another card (its width shrinks, down to 160,
    /// and its height is capped, so there is always room). Staying off the
    /// controls is best effort: it is tried first, then dropped, then only the
    /// control the card is about is kept clear, and last of all the card may sit
    /// over a control. The one exception is a window too small to hold all the
    /// cards at the narrowest width; then cards are still inside the bounds but
    /// may overlap.
    private func place(_ card: TourCard, near target: NSRect, within limit: NSRect,
                       controls: [NSRect], cards taken: [NSRect]) -> NSRect {
        var widths: [CGFloat] = []
        for w in [260, 220, 190, 160] as [CGFloat] {
            let width = min(w, limit.width)
            if !widths.contains(width) { widths.append(width) }
        }
        let tiers: [[NSRect]] = [taken + controls + [target], taken + [target], taken]
        // Wide beats clear of controls only within a tier: try the roomy tier at every
        // width before giving up on avoiding the controls.
        for obstacles in tiers {
            for width in widths {
                let size = card.fit(width: width, maxHeight: limit.height)
                if let spot = find(size, near: target, within: limit, avoiding: obstacles) { return spot }
            }
        }
        let size = card.fit(width: widths.last ?? limit.width, maxHeight: limit.height)
        return NSRect(origin: NSPoint(x: limit.minX, y: limit.minY), size: size)
    }

    private func find(_ size: NSSize, near target: NSRect, within limit: NSRect, avoiding: [NSRect]) -> NSRect? {
        func clamp(_ r: NSRect) -> NSRect {
            var r = r
            r.origin.x = min(max(r.minX, limit.minX), limit.maxX - r.width)
            r.origin.y = min(max(r.minY, limit.minY), limit.maxY - r.height)
            return r
        }
        func free(_ r: NSRect) -> Bool { !avoiding.contains { overlapping(r, $0) } }
        func box(_ x: CGFloat, _ y: CGFloat) -> NSRect { NSRect(x: x, y: y, width: size.width, height: size.height) }
        let candidates = [
            box(target.minX, target.minY - gap - size.height),
            box(target.minX, target.maxY + gap),
            box(target.maxX + gap, target.midY - size.height / 2),
            box(target.minX - gap - size.width, target.midY - size.height / 2),
            box(target.midX - size.width / 2, target.minY - gap - size.height),
            box(target.midX - size.width / 2, target.maxY + gap),
        ].map(clamp)
        if let hit = candidates.first(where: free) { return hit }
        var best: NSRect?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        var y = limit.minY
        while y + size.height <= limit.maxY + 0.5 {
            var x = limit.minX
            while x + size.width <= limit.maxX + 0.5 {
                let r = clamp(box(x, y))
                if free(r) {
                    let d = hypot(r.midX - target.midX, r.midY - target.midY)
                    if d < bestDistance { best = r; bestDistance = d }
                }
                x += 8
            }
            y += 8
        }
        return best
    }

    // MARK: Drawing

    /// Step mode: the segment from the card's edge to the control's edge, or nil when they touch.
    var connector: (from: NSPoint, to: NSPoint)? {
        guard mode == .stepByStep, targets.indices.contains(index), isVisible(index), cards.indices.contains(index), !cards[index].isHidden else { return nil }
        let target = targetRect(index), card = cards[index].frame
        if card.intersects(target) { return nil }
        func nearest(_ p: NSPoint, in r: NSRect) -> NSPoint { NSPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY)) }
        let from = nearest(NSPoint(x: target.midX, y: target.midY), in: card)
        return (from, nearest(from, in: target))
    }

    override func draw(_ dirtyRect: NSRect) {
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let holes = spotlights
        let dim = NSBezierPath(rect: bounds)
        for hole in holes { dim.append(NSBezierPath(roundedRect: hole, xRadius: 6, yRadius: 6)) }
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(highContrast ? 0.7 : 0.45).setFill()
        dim.fill()
        for hole in holes {
            let ring = NSBezierPath(roundedRect: hole, xRadius: 6, yRadius: 6)
            ring.lineWidth = highContrast ? 3 : 2
            NSColor.controlAccentColor.setStroke()
            ring.stroke()
        }
        // In the step tour, a line from the card to its control, so they can be matched at a glance
        // even when the card could not be put beside it.
        if let line = connector {
            let path = NSBezierPath()
            path.move(to: line.from); path.line(to: line.to)
            path.lineWidth = highContrast ? 3 : 2
            NSColor.controlAccentColor.setStroke()
            path.stroke()
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: line.to.x - 3, y: line.to.y - 3, width: 6, height: 6)).fill()
        }
    }
}
