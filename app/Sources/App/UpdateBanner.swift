// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// The one line that says a newer release exists. It sits under the top bar, like the offer of
/// the tour, and fills itself with a colour that follows light and dark. It only reports: nothing
/// is downloaded or installed, and View release opens the release page in the browser.
final class UpdateBannerView: NSView {
    let words = NSTextField(labelWithString: "")
    let viewRelease = NSButton(title: "View release", target: nil, action: nil)
    let skip = NSButton(title: "Skip this version", target: nil, action: nil)
    let close = NSButton(title: "", target: nil, action: nil)
    private(set) var notice: ReleaseNotice?

    var onView: (ReleaseNotice) -> Void = { _ in }
    var onSkip: (ReleaseNotice) -> Void = { _ in }
    var onClose: () -> Void = {}

    /// What the banner says for a release.
    static func message(for notice: ReleaseNotice) -> String { "webOS on macOS \(notice.version) is available" }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        words.font = .systemFont(ofSize: NSFont.systemFontSize)
        words.textColor = .labelColor
        // One line. If the window is ever too narrow for all of it, the words give way, not the buttons.
        words.lineBreakMode = .byTruncatingTail
        words.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        for b in [viewRelease, skip, close] { b.setContentCompressionResistancePriority(.required, for: .horizontal) }
        for b in [viewRelease, skip] { b.bezelStyle = .rounded; b.controlSize = .small }
        viewRelease.target = self; viewRelease.action = #selector(viewTapped)
        viewRelease.setAccessibilityLabel("View release: opens the release page in your browser")
        skip.target = self; skip.action = #selector(skipTapped)
        skip.setAccessibilityLabel("Skip this version: stops telling you about it")
        // A small x. The symbol may be missing; the words stay.
        close.bezelStyle = .inline
        close.isBordered = false
        close.imagePosition = .imageOnly
        if let image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close this notice") {
            close.image = image
        } else {
            close.title = "Close"; close.imagePosition = .noImage; close.isBordered = true; close.bezelStyle = .rounded; close.controlSize = .small
        }
        close.target = self; close.action = #selector(closeTapped)
        close.setAccessibilityLabel("Close this notice: hides it until the next time the app opens")
        close.toolTip = "Close this notice"
        close.widthAnchor.constraint(greaterThanOrEqualToConstant: 20).isActive = true
        close.heightAnchor.constraint(greaterThanOrEqualToConstant: 20).isActive = true
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [words, spacer, viewRelease, skip, close])
        row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        setAccessibilityElement(false)
        setAccessibilityLabel("A newer release is available")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The buttons in the order the keyboard reaches them.
    var buttons: [NSButton] { [viewRelease, skip, close] }

    func show(_ notice: ReleaseNotice) {
        self.notice = notice
        let message = Self.message(for: notice)
        words.stringValue = message
        words.setAccessibilityLabel(message)
        isHidden = false
    }
    func hide() { isHidden = true; notice = nil }

    @objc private func viewTapped() { if let notice { onView(notice) } }
    @objc private func skipTapped() { if let notice { onSkip(notice) } }
    @objc private func closeTapped() { onClose() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.unemphasizedSelectedContentBackgroundColor.setFill()
        bounds.fill()
        // A hairline at the foot keeps it apart from whatever is below.
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

/// The words of the dialog the menu command shows, one per outcome.
enum UpdateReport {
    static func newer(_ notice: ReleaseNotice, running: AppVersion) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = UpdateBannerView.message(for: notice)
        alert.informativeText = "You have \(running). The app does not download or install anything by itself: View release opens the page that describes it and has the download."
        alert.addButton(withTitle: "View release")
        alert.addButton(withTitle: "Not Now")
        return alert
    }

    static func current(_ running: AppVersion) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "You have the latest version, \(running)"
        alert.informativeText = "The release list on GitHub has nothing newer. Nothing was downloaded."
        alert.addButton(withTitle: "OK")
        return alert
    }

    static func unavailable() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "This build has no version number to compare"
        alert.informativeText = "It is a development build, so there is nothing to check against. The app you download from the release page does."
        alert.addButton(withTitle: "OK")
        return alert
    }

    /// The message that goes into the error alert, so Copy Details sends it with the app's version.
    static func failure(_ error: UpdateCheckError) -> String { "Could not check for updates. \(error)" }
}
