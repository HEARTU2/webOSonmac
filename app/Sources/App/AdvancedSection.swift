// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// A section of the window that is folded away until someone asks for it: one plain
/// header that always shows, and the rows it keeps. It is for the developer tools, so
/// that the everyday window shows only what a beginner needs.
///
/// The header is a real button: Tab reaches it, Space or Return opens and closes it, and
/// VoiceOver announces it as collapsed or expanded. Opening and closing are immediate, so
/// nothing depends on animation (and Reduce Motion has nothing to turn off). The rows are
/// only hidden, never removed, so everything that acts on them (menu commands, the tour)
/// keeps working while the section is closed.
final class AdvancedSection: NSView {
    static let title = "Advanced: developer tools"
    static let help = "Shows or hides the developer shell, port forwards, named snapshots and the developer console."

    /// The always-visible control that opens and closes the section.
    let header: NSButton
    private let rows: [NSView]
    private let onToggle: (Bool) -> Void
    private let body = NSStackView()

    /// Whether the rows are shown. Changing it (by the header or in code) reports the new state once.
    var isOpen: Bool {
        didSet {
            guard isOpen != oldValue else { return }
            apply()
            onToggle(isOpen)
        }
    }

    init(rows: [NSView], open: Bool, onToggle: @escaping (Bool) -> Void) {
        self.rows = rows
        self.isOpen = open
        self.onToggle = onToggle
        header = NSButton(title: Self.title, target: nil, action: nil)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        header.target = self
        header.action = #selector(headerPressed)
        header.isBordered = false
        header.setButtonType(.momentaryPushIn)
        header.alignment = .left
        header.font = .systemFont(ofSize: 12, weight: .semibold)
        header.imagePosition = .imageLeading
        header.imageHugsTitle = true
        header.focusRingType = .default
        header.contentTintColor = .labelColor
        header.setContentHuggingPriority(.defaultHigh, for: .vertical)
        header.setAccessibilityRole(.disclosureTriangle)
        header.setAccessibilityLabel(Self.title)
        header.setAccessibilityHelp(Self.help)
        header.toolTip = Self.help

        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 8
        for row in rows { body.addArrangedSubview(row) }
        let stack = NSStackView(views: [header, body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            body.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        apply()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func headerPressed() { isOpen.toggle() }

    /// Brings the rows, the arrow and the spoken state in line with `isOpen`.
    private func apply() {
        for row in rows { row.isHidden = !isOpen }
        body.isHidden = !isOpen
        header.setAccessibilityExpanded(isOpen)
        let arrow = NSImage(systemSymbolName: isOpen ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
        header.image = arrow?.withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        // Where symbols are missing the title stands alone; the spoken state is the same.
        header.invalidateIntrinsicContentSize()
        needsLayout = true
    }
}
