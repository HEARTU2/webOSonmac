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
        exit(failures == 0 ? 0 : 1)
    }
}
