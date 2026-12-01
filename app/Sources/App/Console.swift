// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

// MARK: - Developer console

private let consoleText = NSColor(calibratedWhite: 0.86, alpha: 1)
private let consoleFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

/// Light text on a dark field, in either system appearance.
func configureConsole(_ console: NSTextView) {
    console.isEditable = false
    console.isSelectable = true
    console.isRichText = false
    console.font = consoleFont
    console.textColor = consoleText
    console.backgroundColor = NSColor(calibratedWhite: 0.07, alpha: 1)
    console.textContainerInset = NSSize(width: 6, height: 6)
    console.autoresizingMask = [.width]
}

func appendConsole(_ text: String, to console: NSTextView) {
    // Appended text carries no styling of its own, and would be drawn black.
    console.textStorage?.append(NSAttributedString(string: text, attributes: [.font: consoleFont, .foregroundColor: consoleText]))
    console.scrollToEndOfDocument(nil)
}
