// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

/// Whether windows are put on the screen. Tests turn it off; the app never does.
enum Presentation {
    static var headless = false
    static func front(_ window: NSWindow?) {
        guard !headless else { return }
        window?.makeKeyAndOrderFront(nil)
    }
}

/// The first window a new person sees, and the one Help, then Welcome, reopens.
///
/// It offers two ways in and keeps each short:
/// * Guide me: choose a version, get its files (download or import, with the
///   consent and checks the New Device window has), create the device. The main
///   window then starts it and walks through its controls.
/// * Show me where things are: closes this window and labels the main window.
/// Every page can be left with Skip (or Esc), every control can be reached with
/// the keyboard, and nothing is decided for the person: the update setting is only
/// stored, and nothing is downloaded before the consent notice is accepted.
final class WelcomeController: NSWindowController, NSWindowDelegate {
    enum Page: Equatable { case start, version, files }

    static let title = "Welcome to webOS on macOS"
    static let guideTitle = "Guide me"
    static let mapTitle = "I know my way around: show me where things are"
    static let updatesTitle = "Check for updates when the app opens"
    static let contentWidth: CGFloat = 560

    /// Whether the guided path may begin: nil, or the reason it may not.
    var guideBlocker: () -> String? = { nil }
    /// A device was created by the guided path; the main window starts it and takes the tour.
    var onDeviceCreated: ((DeviceRecord) -> Void)?
    /// "Show me where things are" was chosen.
    var onShowMap: (() -> Void)?
    /// The person left the welcome without finishing (Skip, Esc or the close button).
    var onSkip: (() -> Void)?

    let setup: SetupController
    private let defaults: UserDefaults
    private let sources: URL
    private(set) var page: Page = .start

    private let host = NSView()
    private var primary: NSButton?
    private let versionPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let versionNote = NSTextField(wrappingLabelWithString: "")
    private let guideNote = NSTextField(wrappingLabelWithString: "")
    private(set) var updatesCheck = NSButton(checkboxWithTitle: WelcomeController.updatesTitle, target: nil, action: nil)
    private(set) var pageButtons: [NSButton] = []
    private var heading = NSTextField(labelWithString: "")
    private var filesHost = NSView()

    var busy: Bool { setup.busy }
    var downloading: Bool { setup.downloading }
    var failed: Bool { setup.failed }
    /// The words of the current page's title, for tests and VoiceOver.
    var pageTitle: String { heading.stringValue }

    init(library: DeviceLibrary, downloader: ImageDownloader? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.sources = library.sources
        setup = SetupController(library: library, downloader: downloader)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.contentWidth, height: 360),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = Self.title
        super.init(window: window)
        window.delegate = self
        window.isReleasedWhenClosed = false
        host.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: content.topAnchor),
            host.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content
        updatesCheck.state = Welcome.checksForUpdates(stored: defaults.object(forKey: Welcome.checkForUpdatesKey) as? Bool) ? .on : .off
        updatesCheck.target = self; updatesCheck.action = #selector(updatesChanged)
        versionPopup.target = self; versionPopup.action = #selector(versionChanged)
        versionPopup.setAccessibilityLabel("webOS version")
        for (version, name) in Self.versions(in: library.sources) { versionPopup.addItem(withTitle: name); versionPopup.lastItem?.representedObject = version }
        selectVersion("2.2.4")
        setup.onPrepared = { [weak self] in self?.setup.createDevice() }
        setup.onCreated = { [weak self] record in self?.deviceCreated(record) }
        setup.onStateChange = { [weak self] in self?.syncBusy() }
        busyNote.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        busyNote.preferredMaxLayoutWidth = Self.contentWidth - 48
        busyNote.isHidden = true
        show(.start)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Words

    /// The versions the app knows and the names the list shows. 2.2.4 is recommended.
    static func versions(in sources: URL) -> [(String, String)] {
        let known = (try? ConfigLoader.load(root: sources).versions.keys.sorted()) ?? ["1.4.5", "2.2.4", "3.0.5"]
        return known.map { ($0, $0 == "2.2.4" ? "webOS \($0) (recommended)" : "webOS \($0)") }
    }

    static func describe(_ version: String, dependency: String?) -> String {
        let text: String
        switch version {
        case "1.4.5": text = "The first webOS phone, like the Palm Pre. A small screen, 320 by 480."
        case "2.2.4": text = "A later phone, like the HP Pre 3. A good place to start. Screen 480 by 800."
        case "3.0.5": text = "The tablet, like the HP TouchPad. A wide screen, 1024 by 768."
        default: text = "webOS \(version)."
        }
        guard let dependency, dependency != version else { return text }
        return text + " It also needs the webOS \(dependency) files, so both are fetched together."
    }

    private var chosenVersion: String { (versionPopup.selectedItem?.representedObject as? String) ?? "2.2.4" }
    private func selectVersion(_ version: String) {
        if let index = versionPopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == version }) { versionPopup.selectItem(at: index) }
        versionChanged()
    }
    @objc private func versionChanged() {
        let dependency = (try? ConfigLoader.paths(root: sources, version: chosenVersion))?.profile.boot_iso_version
        versionNote.stringValue = Self.describe(chosenVersion, dependency: dependency)
    }
    @objc private func updatesChanged() {
        defaults.set(updatesCheck.state == .on, forKey: Welcome.checkForUpdatesKey)
    }
    /// Shows the stored choice again, after Preferences changed it.
    func syncUpdatesCheck() {
        updatesCheck.state = Welcome.checksForUpdates(stored: defaults.object(forKey: Welcome.checkForUpdatesKey) as? Bool) ? .on : .off
    }

    // MARK: - Showing

    /// Opens the window on its first page, or on the page where setup is still going on.
    func present() {
        if !setup.busy { show(.start) }
        window?.center()
        Presentation.front(window)
    }

    private func label(_ text: String, font: NSFont, color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = font; field.textColor = color
        field.preferredMaxLayoutWidth = Self.contentWidth - 48
        field.isSelectable = false
        return field
    }
    private func pushButton(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        b.setAccessibilityLabel(title)
        pageButtons.append(b)
        return b
    }
    private func skipButton() -> NSButton {
        let b = pushButton("Skip", #selector(skip))
        skipControl = b
        b.keyEquivalent = "\u{1b}"
        b.setAccessibilityHelp("Closes the welcome. You can open it again from Help, then Welcome.")
        return b
    }
    private func buttonRow(_ buttons: [NSButton]) -> NSStackView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [spacer] + buttons)
        row.orientation = .horizontal; row.spacing = 8
        return row
    }

    func show(_ target: Page) {
        page = target
        pageButtons = []
        host.subviews.forEach { $0.removeFromSuperview() }
        filesHost.subviews.forEach { $0.removeFromSuperview() }
        filesHost = NSView()
        filesBack = nil
        let heading: String
        var views: [NSView] = []
        switch target {
        case .start:
            heading = Self.title
            let guide = pushButton(Self.guideTitle, #selector(guideMe))
            guide.keyEquivalent = "\r"
            primary = guide
            guideNote.stringValue = ""; guideNote.isHidden = true
            guideNote.font = .systemFont(ofSize: NSFont.systemFontSize); guideNote.textColor = .secondaryLabelColor
            guideNote.preferredMaxLayoutWidth = Self.contentWidth - 48
            let guideCaption = label("Set up your first device step by step, then take a short tour of the window.", font: .systemFont(ofSize: NSFont.smallSystemFontSize), color: .secondaryLabelColor)
            let map = pushButton(Self.mapTitle, #selector(showMap))
            let mapCaption = label("Look at the main window with every control named. No device is needed.", font: .systemFont(ofSize: NSFont.smallSystemFontSize), color: .secondaryLabelColor)
            guide.setAccessibilityHelp(guideCaption.stringValue); map.setAccessibilityHelp(mapCaption.stringValue)
            views = [label("Run classic Palm and HP webOS phones and tablets on your Mac. Choose how you would like to begin.", font: .systemFont(ofSize: NSFont.systemFontSize)),
                     guide, guideCaption, map, mapCaption, guideNote, updatesCheck, buttonRow([skipButton()])]
        case .version:
            heading = "Choose a webOS version"
            let next = pushButton("Next", #selector(chooseVersion)); next.keyEquivalent = "\r"; primary = next
            let back = pushButton("Back", #selector(goBack))
            views = [label("Each version looks different. If you are not sure, keep the one already chosen.", font: .systemFont(ofSize: NSFont.systemFontSize)),
                     versionPopup, versionNote, buttonRow([skipButton(), back, next])]
        case .files:
            heading = "Get the webOS files"
            primary = nil
            let back = pushButton("Back", #selector(goBack))
            filesBack = back
            let content = setup.content
            content.translatesAutoresizingMaskIntoConstraints = false
            filesHost.translatesAutoresizingMaskIntoConstraints = false
            filesHost.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: filesHost.topAnchor, constant: -24), content.bottomAnchor.constraint(equalTo: filesHost.bottomAnchor, constant: 24),
                content.leadingAnchor.constraint(equalTo: filesHost.leadingAnchor, constant: -24), content.trailingAnchor.constraint(equalTo: filesHost.trailingAnchor, constant: 24),
            ])
            setup.guided = true
            setup.select(version: chosenVersion)
            views = [label("webOS is not part of this app. Download the files, or import a file you already have. Nothing is downloaded until you agree. When the files are ready, your device is created.", font: .systemFont(ofSize: NSFont.systemFontSize)),
                     filesHost, busyNote, buttonRow([skipButton(), back])]
        }
        self.heading = label(heading, font: .systemFont(ofSize: 20, weight: .semibold))
        self.heading.setAccessibilityRole(.staticText)
        let stack = NSStackView(views: [self.heading] + views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.setCustomSpacing(4, after: self.heading)
        stack.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(stack)
        var constraints = [
            stack.topAnchor.constraint(equalTo: host.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -20),
        ]
        for view in views where view is NSStackView || view === filesHost { constraints.append(view.widthAnchor.constraint(equalTo: stack.widthAnchor)) }
        if target == .start { stack.setCustomSpacing(2, after: views[1]); stack.setCustomSpacing(2, after: views[3]); stack.setCustomSpacing(18, after: views[2]); stack.setCustomSpacing(18, after: views[4]) }
        NSLayoutConstraint.activate(constraints)
        window?.defaultButtonCell = primary?.cell as? NSButtonCell
        fitToContent()
        window?.makeFirstResponder(primary ?? setup.content)
        syncBusy()
        announce(heading)
    }
    private var filesBack: NSButton?
    private var skipControl: NSButton?
    private let busyNote = NSTextField(wrappingLabelWithString: "")
    private var lastBusy = false

    /// While setup is running Skip, Back and the close button are switched off, and a line says why.
    /// (Letting Skip cancel a download would be safe, but a button that cancels work without saying so
    /// is worse than one that is plainly off. Creating the device cannot be stopped at all.)
    /// Quitting the app is still possible: it asks, and leaves no half-made device.
    private func syncBusy() {
        let busy = setup.busy
        for control in [skipControl, filesBack] { control?.isEnabled = !busy }
        let note = setup.downloading
            ? "A download is running. To go back or skip, press Cancel Download first, or wait for it to finish."
            : "This step cannot be stopped. Please wait for it to finish."
        busyNote.stringValue = note
        busyNote.isHidden = !busy || page != .files
        skipControl?.setAccessibilityHelp(busy ? note : "Closes the welcome. You can open it again from Help, then Welcome.")
        filesBack?.setAccessibilityHelp(busy ? note : nil)
        window?.standardWindowButton(.closeButton)?.isEnabled = !busy
        if busy != lastBusy {
            lastBusy = busy
            if busy && page == .files { announce(note) }
        }
        if page == .files { fitToContent() }
    }
    /// The text shown while setup runs, for tests.
    var busyNoteText: String? { busyNote.isHidden ? nil : busyNote.stringValue }
    var skipEnabled: Bool { skipControl?.isEnabled ?? false }
    var backEnabled: Bool { filesBack?.isEnabled ?? false }
    var closeButtonEnabled: Bool { window?.standardWindowButton(.closeButton)?.isEnabled ?? false }

    /// Sizes the window to its page. Called again if the text size changes.
    func fitToContent() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.contentWidth, height: ceil(host.fittingSize.height))
        window.setContentSize(size)
        content.layoutSubtreeIfNeeded()
    }

    private func announce(_ words: String) {
        guard let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: - Choices

    @objc private func guideMe() {
        if let reason = guideBlocker() { guideNote.stringValue = reason; guideNote.isHidden = false; fitToContent(); announce(reason); return }
        show(.version)
    }
    @objc private func chooseVersion() { show(.files) }
    @objc private func goBack() {
        guard !setup.busy else { return }
        show(page == .files ? .version : .start)
    }
    @objc private func showMap() {
        close()
        onShowMap?()
    }
    /// Leaves the welcome. The person has seen it, so it does not come back by itself.
    @objc func skip() {
        guard !setup.busy else { return }
        defaults.set(true, forKey: Welcome.seenKey)
        close()
        onSkip?()
    }
    private func deviceCreated(_ record: DeviceRecord) {
        close()
        onDeviceCreated?(record)
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Setup that is still running is stopped with Cancel Download, or finishes.
        if setup.busy { return false }
        defaults.set(true, forKey: Welcome.seenKey)
        DispatchQueue.main.async { self.onSkip?() }
        return true
    }
}
