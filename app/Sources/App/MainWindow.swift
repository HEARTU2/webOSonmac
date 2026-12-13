// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

/// The strip that offers the tour. It fills itself with a colour that follows light and dark.
final class NoticeBarView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.unemphasizedSelectedContentBackgroundColor.setFill()
        bounds.fill()
    }
}

/// What the window needs from a running guest to install packages into it. The emulator is
/// one; tests give it a stand-in that never starts a machine.
protocol PackageGuest: AnyObject {
    var running: Bool { get }
    var isBusy: Bool { get }
    /// Whether the guest was started with the developer shell.
    var developerShellEnabled: Bool { get }
    func restart(with options: GuestOptions)
    func installIPK(at url: URL, completion: @escaping (Result<String, Error>) -> Void)
}
extension Emulator: PackageGuest {}

/// The sidebar's background. It follows light and dark mode when the appearance changes while
/// the app is open (a colour fixed when the view is made would not).
final class SidebarView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

final class MainWindowController: NSWindowController, NSWindowDelegate, EmulatorDelegate {
    private let projectRoot: URL
    private var library: DeviceLibrary?
    private var devices: [DeviceRecord] = []
    private var setupController: SetupController?
    private(set) var welcome: WelcomeController?
    private let defaults: UserDefaults
    private let downloader: ImageDownloader?
    private var tour: TourOverlay?
    private var setupFailure: String?
    private var libraryBusy = false { didSet { if libraryBusy { lastOperationFailed = false } } }
    private var snapshotsInFlight = 0
    private var lastOperationFailed = false
    private var config: VersionConfig?
    private var emulator: Emulator?
    private var didShowError = false

    private let devicePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let overlayCheck = NSButton(checkboxWithTitle: "Touch overlay", target: nil, action: nil)
    private let frameCheck = NSButton(checkboxWithTitle: "Device frame", target: nil, action: nil)
    private let networkCheck = NSButton(checkboxWithTitle: "SSH port forward (127.0.0.1:5522)", target: nil, action: nil)
    private let debugForwardsCheck = NSButton(checkboxWithTitle: "Developer ports (Luna, debugger, HTTP)", target: nil, action: nil)
    private let devShellCheck = NSButton(checkboxWithTitle: "Developer root shell", target: nil, action: nil)
    private let offlineCheck = NSButton(checkboxWithTitle: "Offline guest network (blocks internet)", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "idle")
    /// The latest outcome the window has to tell the person, under the offline checkbox: the console
    /// that also records it sits in the Advanced section, which starts closed.
    private let windowNote = NSTextField(wrappingLabelWithString: "")
    private let infoLabel = NSTextField(labelWithString: "")
    private let console = NSTextView()
    private let commandField = NSTextField()
    private let snapshotField = NSTextField()
    private let display = DisplayView()
    private let gestureArea = GestureAreaView()
    private var sidebar: NSView!
    private var mainStack: NSStackView!
    private var topBar: NSStackView!
    private let setupButton = NSButton(title: "New Device…", target: nil, action: nil)
    private let startStopRow = NSStackView()
    private let quickRow = NSStackView()
    private let helpButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let noticeBar = NoticeBarView()
    private var noticeRow: NSStackView?
    private let noticeWords = NSTextField(wrappingLabelWithString: "")
    private let updateBanner = UpdateBannerView()
    /// The constraints that stack whichever notices are showing between the top bar and the display.
    private var noticeChain: [NSLayoutConstraint] = []
    private var advanced: AdvancedSection!
    /// Packages waiting for the guest to come back with the developer shell on.
    private var packagesWaitingForShell: [URL] = []

    /// Show the welcome window at the next launch decision whatever has been seen (for testing).
    var forceWelcome = false
    /// Starts the device the guided path just made. Tests replace it: they never start a machine.
    var startAfterGuide: () -> Void = {}
    /// Whether a device is running or starting or stopping now. Tests replace it; they never start a machine.
    var deviceIsRunning: () -> Bool = { false }
    /// The guest that packages are installed into. Tests replace it; they never start a machine.
    lazy var packageGuest: () -> PackageGuest? = { [weak self] in self?.emulator }
    /// Shows a question and returns the answer. Tests replace it.
    var runAlert: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    /// Receives error messages instead of the alert, if set (for tests).
    var onError: ((String) -> Void)?
    /// How the update check asks. Tests give it a stand-in transport that never reaches the network.
    var updateTransport = UpdateTransport.production
    /// The running app's version, or nil in a build without one (then nothing is asked).
    var runningVersion: AppVersion? = AppVersion(ErrorAlert.appVersion)
    /// Opens a page in the browser. Tests replace it.
    var openPage: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Where Copy Details puts its text. Tests replace it.
    var errorPasteboard: NSPasteboard = .general
    private var manualUpdateCheckRunning = false
    /// Throws when the app's own tools are damaged. Tests replace it.
    var requireIntact: () throws -> Void = { try RuntimeDependencies.requireIntact() }
    /// The device the list has selected, for tests.
    var selectedDeviceID: UUID? { selectedDevice?.id }

    /// `library` and `downloader` are for tests; the app finds its own. With `autoLaunch` off,
    /// nothing is shown until `presentLaunch()` is called.
    init(root: URL, library injected: DeviceLibrary? = nil, downloader: ImageDownloader? = nil,
         defaults: UserDefaults = .standard, autoLaunch: Bool = true) {
        let installed = injected == nil && DeviceLibrary.bundledRuntime != nil && ProcessInfo.processInfo.environment["WEBOS_ROOT"] == nil
        self.projectRoot = injected.map { $0.sources } ?? (installed ? DeviceLibrary.defaultRoot.appendingPathComponent("Sources") : root)
        self.defaults = defaults
        self.downloader = downloader
        library = injected
        if installed {
            let lib = DeviceLibrary()
            do { try lib.initialize(); library = lib } catch { setupFailure = error.localizedDescription }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 840),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Classic webOS"
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 900, height: 620)
        window.center()
        super.init(window: window)
        window.delegate = self
        window.setFrameAutosaveName("ClassicWebOSMainWindow")
        config = try? ConfigLoader.load(root: projectRoot)
        buildUI()
        populateVersions()
        wireInput()
        startAfterGuide = { [weak self] in self?.startEmulator() }
        deviceIsRunning = { [weak self] in self?.emulator?.running == true || self?.emulator?.isBusy == true }
        appendLog("Classic webOS emulator frontend\ndata: \(root.path)\n")
        if let setupFailure { tell("Setup error: \(setupFailure)") }
        let recovered = library?.recoveryNotes ?? []
        for note in recovered { appendLog(note + "\n") }
        // Notes about interrupted work come first; then whatever this launch should show.
        if !recovered.isEmpty {
            if autoLaunch { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.showRecoveryNotes(recovered) } }
        } else if autoLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.presentLaunch() }
        }
        // In the background; the window never waits for it.
        if autoLaunch { DispatchQueue.main.async { self.startLaunchUpdateCheck() } }
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Unfinished work

    /// Work that quitting now would cut short, or nil when it is safe to quit.
    var pendingOperation: String? {
        if libraryBusy { return "The device library is still being updated." }
        if downloading { return "An image download is still running." }
        if setupController?.busy == true || welcome?.busy == true { return "Device setup is still running." }
        if snapshotsInFlight > 0 { return "A snapshot is still being saved or restored." }
        return nil
    }
    var downloading: Bool { setupController?.downloading == true || welcome?.downloading == true }
    var operationFailed: Bool { lastOperationFailed || setupController?.failed == true || welcome?.failed == true }
    func cancelDownload() { setupController?.cancelDownload(); welcome?.setup.cancelDownload() }

    private func showRecoveryNotes(_ notes: [String]) {
        let alert = NSAlert()
        alert.messageText = "An earlier operation did not finish"
        alert.informativeText = notes.joined(separator: "\n\n") + "\n\nNothing was deleted."
        alert.addButton(withTitle: "OK")
        if let window { alert.beginSheetModal(for: window) { _ in self.presentLaunch() } }
    }

    // MARK: - What a launch shows

    /// The welcome for someone new, a one-line offer of the tour for someone who already
    /// has devices, or (as before) the setup window for someone who left the welcome with none.
    func presentLaunch() {
        // Without a device library (developer mode, or one that could not be opened) there is nothing to set up here.
        guard library != nil else { appendLog("The welcome is not shown: this run has no device library.\n"); return }
        let seen = defaults.bool(forKey: Welcome.seenKey), offered = defaults.bool(forKey: Welcome.tourOfferedKey)
        let decision = forceWelcome ? Welcome.welcome : Welcome.decide(deviceCount: devices.count, welcomeSeen: seen, tourOffered: offered)
        switch decision {
        case .welcome: showWelcome()
        case .offerTour: showTourOffer()
        case .nothing: if library != nil && devices.isEmpty { showSetup() }
        }
    }

    /// Opens the welcome window (Help, then Welcome).
    @objc func showWelcome() {
        guard let library else { showError(setupFailure ?? "Open the complete application bundle to use guided setup. Developer mode uses the selected checkout."); return }
        guard !libraryBusy, setupController?.busy != true else { showError("Wait for setup or the device library operation to finish."); return }
        if welcome == nil {
            let controller = WelcomeController(library: library, downloader: downloader, defaults: defaults)
            controller.guideBlocker = { [weak self] in
                self?.deviceIsRunning() == true ? "Stop the current device before running setup." : nil
            }
            controller.onShowMap = { [weak self] in self?.startTour(.map) }
            controller.onDeviceCreated = { [weak self] record in self?.guideCreatedDevice(record) }
            welcome = controller
        }
        welcome?.present()
    }

    private func guideCreatedDevice(_ record: DeviceRecord) {
        // The welcome stays open while setup runs, so a device may have been started meanwhile.
        // It is left running and selected; the new one waits to be started, and the tour is only offered.
        if deviceIsRunning() {
            let keep = selectedDevice?.id.uuidString
            populateVersions()
            if let keep, let index = devicePopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == keep }) {
                devicePopup.selectItem(at: index); updateInfo()
            }
            let words = "Your new device is ready. Stop the running one, choose the new one in the list and press Start."
            appendLog(words + "\n"); setStatus("new device ready")
            showTourOffer(words + " Want a quick look around too?")
            Presentation.front(window)
            return
        }
        defaults.set(record.id.uuidString, forKey: "SelectedDevice")
        populateVersions(); deviceChanged()
        Presentation.front(window)
        startAfterGuide()
        startTour(.stepByStep)
    }

    // MARK: - The tour

    /// The controls the tour points at, in its order. A stop with no control is left out.
    func tourTargets() -> [(TourStop, NSView)] {
        let views: [String: NSView] = ["device": devicePopup, "newDevice": setupButton, "startStop": startStopRow, "screen": display,
                                       "gestures": gestureArea, "quickState": quickRow, "network": offlineCheck,
                                       // The header is always shown, so the stop works with the section closed.
                                       "advanced": advanced.header, "help": helpButton]
        return TourStop.all.compactMap { stop in views[stop.id].map { (stop, $0) } }
    }

    private func commonAncestor(_ views: [NSView]) -> NSView? {
        guard var ancestor = views.first?.superview else { return nil }
        while !views.allSatisfy({ $0.isDescendant(of: ancestor) }) { guard let up = ancestor.superview else { return nil }; ancestor = up }
        return ancestor
    }

    /// Starts the step-by-step tour or the map of the controls. The welcome is counted as
    /// seen when it ends, however it ends.
    func startTour(_ mode: TourOverlay.Mode) {
        tour?.close()
        Presentation.front(window)
        let targets = tourTargets()
        guard let ancestor = commonAncestor(targets.map { $0.1 }) else { defaults.set(true, forKey: Welcome.seenKey); return }
        let overlay = TourOverlay(targets: targets, mode: mode, onClose: { [weak self] in
            self?.tour = nil
            self?.defaults.set(true, forKey: Welcome.seenKey)
        })
        overlay.frame = ancestor.bounds
        tour = overlay
        // onClose may run as soon as it is added, if there is nothing to show.
        ancestor.addSubview(overlay, positioned: .above, relativeTo: nil)
    }
    var tourIsShowing: Bool { tour != nil }

    // MARK: - The offer to people who already have devices

    private func showTourOffer(_ message: String = "Want a quick look around? A short tour shows what each control does.") {
        defaults.set(true, forKey: Welcome.tourOfferedKey)
        noticeWords.stringValue = message
        noticeWords.setAccessibilityLabel(message)
        if let window { NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]) }
        noticeBar.isHidden = false
        relayoutNotices()
    }
    @objc private func tourOfferAccepted() { hideTourOffer(); startTour(.stepByStep) }
    @objc private func tourOfferDeclined() { hideTourOffer() }
    private func hideTourOffer() {
        noticeBar.isHidden = true
        relayoutNotices()
    }

    /// Stacks the notices that are showing, the update banner above the tour offer, between the top bar
    /// and the display; with none showing the display starts right under the top bar.
    private func relayoutNotices() {
        NSLayoutConstraint.deactivate(noticeChain)
        var above: NSView = topBar
        var chain: [NSLayoutConstraint] = []
        for bar in [updateBanner, noticeBar] where !bar.isHidden {
            chain.append(bar.topAnchor.constraint(equalTo: above.bottomAnchor))
            above = bar
        }
        chain.append(mainStack.topAnchor.constraint(equalTo: above.bottomAnchor))
        noticeChain = chain
        NSLayoutConstraint.activate(chain)
    }
    var tourOfferIsShowing: Bool { !noticeBar.isHidden }
    /// The notice's view, for tests that draw and measure it.
    var noticeView: [NSView] { [noticeBar] }
    /// The update banner's view, for tests that draw and measure it.
    var updateBannerView: NSView { updateBanner }
    var tourOfferText: String { noticeWords.stringValue }
    /// Whether the one-line notice's first control is where a keyboard user can reach it.
    var tourOfferButtons: [NSButton] { (noticeRow?.arrangedSubviews ?? []).compactMap { $0 as? NSButton } }

    // MARK: - Updates

    private var checkForUpdatesSetting: Bool? { defaults.object(forKey: Welcome.checkForUpdatesKey) as? Bool }

    /// Looks for a newer release in the background, if the person has not turned that off and this is
    /// not a test or automation run (see `UpdateCheck.mayCheckAtLaunch`). Whatever goes wrong is
    /// ignored: the banner appears only when a newer release is found. Returns whether it asked.
    @discardableResult
    func startLaunchUpdateCheck(arguments: [String] = CommandLine.arguments,
                                environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        UpdateCheck.checkAtLaunch(setting: checkForUpdatesSetting, arguments: arguments, environment: environment, running: runningVersion,
                                  skipping: defaults.string(forKey: Welcome.skippedUpdateKey), transport: updateTransport) { [weak self] result in
            DispatchQueue.main.async {
                // The person may have turned it off, or left, while the answer was on its way.
                guard let self, self.window != nil, Welcome.checksForUpdates(stored: self.checkForUpdatesSetting),
                      case .success(let found) = result, let notice = found else { return }
                self.showUpdateBanner(notice)
            }
        }
    }

    private func buildUpdateBanner() {
        updateBanner.onView = { [weak self] notice in self?.openPage(notice.page) }
        updateBanner.onSkip = { [weak self] notice in
            self?.defaults.set(notice.version, forKey: Welcome.skippedUpdateKey)
            self?.hideUpdateBanner()
        }
        updateBanner.onClose = { [weak self] in self?.hideUpdateBanner() }
    }

    private func showUpdateBanner(_ notice: ReleaseNotice) {
        updateBanner.show(notice)
        relayoutNotices()
        let message = UpdateBannerView.message(for: notice)
        if let window { NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue]) }
    }
    private func hideUpdateBanner() {
        updateBanner.hide()
        relayoutNotices()
    }
    var updateBannerIsShowing: Bool { !updateBanner.isHidden }
    var updateBannerText: String { updateBanner.words.stringValue }
    var updateBannerButtons: [NSButton] { updateBanner.buttons }

    /// App menu, Check for Updates…: asks now, whatever the preference and any skipped version, and
    /// says what came of it in every case. Nothing is downloaded.
    @objc func checkForUpdates() {
        guard !manualUpdateCheckRunning else { return }
        guard let running = runningVersion else { _ = runAlert(UpdateReport.unavailable()); return }
        manualUpdateCheckRunning = true
        appendLog("Checking for updates…\n")
        UpdateCheck.check(running: running, skipping: nil, transport: updateTransport) { [weak self] result in
            DispatchQueue.main.async { self?.reportUpdateCheck(result, running: running) }
        }
    }

    private func reportUpdateCheck(_ result: Result<ReleaseNotice?, UpdateCheckError>, running: AppVersion) {
        manualUpdateCheckRunning = false
        switch result {
        case .success(let notice?):
            if runAlert(UpdateReport.newer(notice, running: running)) == .alertFirstButtonReturn { openPage(notice.page) }
        case .success(nil):
            _ = runAlert(UpdateReport.current(running))
        case .failure(let error):
            let message = UpdateReport.failure(error)
            ErrorAlert.handle(runAlert(ErrorAlert.make(message)), message: message, pasteboard: errorPasteboard)
        }
    }

    // MARK: - UI

    private func buildUI() {
        guard let window else { return }
        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = content

        // top bar
        let start = button("Start", #selector(startEmulator))
        let stop = button("Stop", #selector(stopEmulator))
        let restart = button("Restart", #selector(restartEmulator))
        let shot = button("Screenshot", #selector(takeScreenshot))
        let full = button("Fullscreen", #selector(toggleFullscreen))
        devicePopup.target = self
        devicePopup.action = #selector(deviceChanged)
        devicePopup.setAccessibilityLabel("webOS device")
        display.setAccessibilityLabel("webOS device display")
        display.setAccessibilityRole(.image)
        gestureArea.setAccessibilityLabel("webOS gesture area: tap for cards, swipe right for back")
        overlayCheck.state = .on
        overlayCheck.target = self
        overlayCheck.action = #selector(overlayChanged)
        frameCheck.state = .off
        frameCheck.target = self
        frameCheck.action = #selector(frameChanged)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.lineBreakMode = .byTruncatingTail

        let libraryButton = button("Devices…", #selector(manageDevices))
        setupButton.target = self; setupButton.action = #selector(showSetup)
        setupButton.bezelStyle = .rounded; setupButton.controlSize = .small
        startStopRow.setViews([start, stop, restart], in: .leading)
        startStopRow.orientation = .horizontal; startStopRow.spacing = 8
        helpButton.addItems(withTitles: ["Help", "Classic webOS Help", "Welcome"])
        helpButton.itemArray[1].target = self; helpButton.itemArray[1].action = #selector(showAbout)
        helpButton.itemArray[2].target = self; helpButton.itemArray[2].action = #selector(showWelcome)
        helpButton.controlSize = .small
        helpButton.setAccessibilityLabel("Help")
        topBar = NSStackView(views: [devicePopup, libraryButton, setupButton, frameCheck, startStopRow, shot, full, helpButton, statusLabel])
        topBar.orientation = .horizontal
        topBar.alignment = .centerY
        topBar.spacing = 8
        topBar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        topBar.translatesAutoresizingMaskIntoConstraints = false

        // display + gesture area
        let displayContainer = NSView()
        display.translatesAutoresizingMaskIntoConstraints = false
        gestureArea.translatesAutoresizingMaskIntoConstraints = false
        displayContainer.addSubview(display)
        displayContainer.addSubview(gestureArea)
        NSLayoutConstraint.activate([
            display.topAnchor.constraint(equalTo: displayContainer.topAnchor, constant: 8),
            display.leadingAnchor.constraint(equalTo: displayContainer.leadingAnchor, constant: 8),
            display.trailingAnchor.constraint(equalTo: displayContainer.trailingAnchor, constant: -8),
            display.bottomAnchor.constraint(equalTo: gestureArea.topAnchor, constant: -6),
            gestureArea.leadingAnchor.constraint(equalTo: displayContainer.leadingAnchor),
            gestureArea.trailingAnchor.constraint(equalTo: displayContainer.trailingAnchor),
            gestureArea.bottomAnchor.constraint(equalTo: displayContainer.bottomAnchor),
            gestureArea.heightAnchor.constraint(equalToConstant: 46),
        ])
        displayContainer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        displayContainer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // sidebar
        sidebar = buildSidebar()

        mainStack = NSStackView(views: [displayContainer, sidebar])
        mainStack.orientation = .horizontal
        mainStack.spacing = 0
        mainStack.distribution = .fill
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        sidebar.widthAnchor.constraint(equalToConstant: 360).isActive = true
        // Both sides fill the window's height, however little the sidebar holds when its Advanced section is closed.
        mainStack.alignment = .top
        for side in [displayContainer, sidebar!] {
            side.topAnchor.constraint(equalTo: mainStack.topAnchor).isActive = true
            side.bottomAnchor.constraint(equalTo: mainStack.bottomAnchor).isActive = true
        }

        buildNoticeBar()
        buildUpdateBanner()
        for bar in [topBar!, noticeBar, updateBanner] { bar.setContentCompressionResistancePriority(.required, for: .vertical) }
        content.addSubview(topBar)
        content.addSubview(noticeBar)
        content.addSubview(updateBanner)
        content.addSubview(mainStack)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: content.topAnchor, constant: 28),
            topBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            noticeBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            noticeBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            updateBanner.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            updateBanner.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            mainStack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            mainStack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            mainStack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        relayoutNotices()
    }

    /// One line under the top bar that offers the tour to someone who already has devices.
    private func buildNoticeBar() {
        noticeBar.translatesAutoresizingMaskIntoConstraints = false
        noticeBar.isHidden = true
        let words = noticeWords
        words.stringValue = "Want a quick look around? A short tour shows what each control does."
        words.font = .systemFont(ofSize: NSFont.systemFontSize)
        words.textColor = .labelColor
        words.preferredMaxLayoutWidth = 560
        words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let show = button("Show me", #selector(tourOfferAccepted))
        let later = button("Not now", #selector(tourOfferDeclined))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [words, spacer, show, later])
        row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        noticeBar.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: noticeBar.topAnchor), row.bottomAnchor.constraint(equalTo: noticeBar.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: noticeBar.leadingAnchor), row.trailingAnchor.constraint(equalTo: noticeBar.trailingAnchor),
        ])
        noticeRow = row
        noticeBar.setAccessibilityElement(false)
        noticeBar.setAccessibilityLabel("Offer of a short tour")
    }

    private func buildSidebar() -> NSView {
        let box = SidebarView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.wantsLayer = true

        infoLabel.maximumNumberOfLines = 0
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.font = NSFont.systemFont(ofSize: 11)
        infoLabel.stringValue = "Select a device and press Start."
        // Both are privileged/debug surfaces. Touch and snapshots do not need
        // either, so they are opt-in.
        networkCheck.state = UserDefaults.standard.bool(forKey: "HostForwardsEnabled") ? .on : .off
        networkCheck.target = self
        networkCheck.action = #selector(networkChanged)
        devShellCheck.state = UserDefaults.standard.bool(forKey: "DeveloperShellEnabled") ? .on : .off
        display.integerScaling = UserDefaults.standard.bool(forKey: "IntegerDisplayScaling")
        devShellCheck.target = self
        devShellCheck.action = #selector(developerModeChanged)
        devShellCheck.toolTip = "Adds a root shell inside the guest, reachable only from your user account on this Mac. Required for the console and IPK installation."
        offlineCheck.state = (UserDefaults.standard.object(forKey: "OfflineMode") as? Bool ?? true) ? .on : .off
        offlineCheck.target = self
        offlineCheck.action = #selector(offlineChanged)
        offlineCheck.toolTip = "Stops the guest opening network connections. Touch, package installation and enabled port forwards still work. On a running device the change takes effect after Restart."
        networkCheck.toolTip = "Forwards the guest's SSH server to 127.0.0.1:5522. Anyone using this Mac, and web pages in a browser, can try that port; the guest's root account has no password. On a running device the change takes effect after Restart."
        debugForwardsCheck.state = UserDefaults.standard.bool(forKey: "DebugForwardsEnabled") ? .on : .off
        debugForwardsCheck.target = self
        debugForwardsCheck.action = #selector(debugForwardsChanged)
        debugForwardsCheck.toolTip = "Forwards to 127.0.0.1: 5511 and 5512 (Luna service bus), 5858 (debugger), 9991 (inspector) and 5580 (HTTP, guest port 8080). None asks who connects; anyone using this Mac, and web pages in a browser, can try them. For development only. On a running device the change takes effect after Restart."
        windowNote.font = NSFont.systemFont(ofSize: 11)
        windowNote.maximumNumberOfLines = 0
        windowNote.preferredMaxLayoutWidth = 336
        windowNote.isHidden = true

        let snapLabel = NSTextField(labelWithString: "Snapshots")
        snapLabel.font = NSFont.boldSystemFont(ofSize: 12)
        snapshotField.placeholderString = "snapshot name"
        let save = button("Save", #selector(saveSnapshot))
        let restore = button("Restore", #selector(restoreSnapshot))
        let list = button("List", #selector(listSnapshots))
        let snapRow = NSStackView(views: [snapshotField, save, restore, list])
        snapRow.orientation = .horizontal
        snapRow.spacing = 6

        let quickSave = button("Quick Save", #selector(quickSave))
        let quickResume = button("Quick Resume", #selector(quickResume))
        quickRow.setViews([quickSave, quickResume], in: .leading)
        quickRow.orientation = .horizontal
        quickRow.spacing = 6
        let quickHint = NSTextField(wrappingLabelWithString: "Quick Resume brings the device back exactly as you saved it. It is not a faster way to start.")
        quickHint.textColor = .secondaryLabelColor
        quickHint.font = NSFont.systemFont(ofSize: 11)
        quickHint.maximumNumberOfLines = 3
        quickHint.preferredMaxLayoutWidth = 336

        let dropLabel = NSTextField(wrappingLabelWithString: "Drop an .ipk on the display to install it. If the developer shell is off, you are asked whether to turn it on.")
        dropLabel.textColor = .secondaryLabelColor
        dropLabel.font = NSFont.systemFont(ofSize: 11)
        dropLabel.maximumNumberOfLines = 0
        dropLabel.preferredMaxLayoutWidth = 320

        let consoleLabel = NSTextField(labelWithString: "Developer console")
        consoleLabel.font = NSFont.boldSystemFont(ofSize: 12)

        configureConsole(console)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = console
        // The console gives way first when the window is small, so that nothing above it is squeezed.
        let minimumConsole = scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 220)
        minimumConsole.priority = NSLayoutConstraint.Priority(100)
        minimumConsole.isActive = true

        commandField.isEnabled = devShellCheck.state == .on
        commandField.placeholderString = devShellCheck.state == .on
            ? "guest shell command"
            : "Developer shell is disabled by default"
        commandField.target = self
        commandField.action = #selector(runCommand)
        let run = button("Run", #selector(runCommand))
        let clear = button("Clear", #selector(clearConsole))
        let cmdRow = NSStackView(views: [commandField, run, clear])
        cmdRow.orientation = .horizontal
        cmdRow.spacing = 6

        // The developer tools sit in one folded section, which starts open for someone who
        // already turned the developer shell on and otherwise stays closed until it is opened.
        let stored = defaults.object(forKey: Welcome.advancedOpenKey) as? Bool
        advanced = AdvancedSection(rows: [devShellCheck, networkCheck, debugForwardsCheck, snapLabel, snapRow, dropLabel, consoleLabel, scroll, cmdRow],
                                   open: Welcome.advancedStartsOpen(stored: stored, developerShell: devShellCheck.state == .on),
                                   onToggle: { [weak self] open in self?.defaults.set(open, forKey: Welcome.advancedOpenKey) })

        let stack = NSStackView(views: [infoLabel, offlineCheck, windowNote, quickRow, quickHint, advanced])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            advanced.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24),
            scroll.widthAnchor.constraint(equalTo: advanced.widthAnchor),
            snapRow.widthAnchor.constraint(lessThanOrEqualTo: advanced.widthAnchor),
            cmdRow.widthAnchor.constraint(equalTo: advanced.widthAnchor),
        ])
        // The developer console absorbs extra vertical space and gives way first.
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        scroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        advanced.setContentHuggingPriority(.defaultLow, for: .vertical)
        advanced.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return box
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        b.controlSize = .small
        return b
    }

    private func populateVersions() {
        devicePopup.removeAllItems()
        if let library {
            do { devices = try library.records(); for warning in library.recordWarnings { tell(warning) } } catch { showError(error.localizedDescription); return }
            for device in devices {
                devicePopup.addItem(withTitle: "\(device.name) · \(device.version)")
                devicePopup.lastItem?.representedObject = device.id.uuidString
            }
            let args = CommandLine.arguments
            let requested = args.firstIndex(of: "--device").flatMap { $0 + 1 < args.count ? UUID(uuidString: args[$0 + 1])?.uuidString : nil }
            if let selected = requested ?? UserDefaults.standard.string(forKey: "SelectedDevice"),
               let index = devicePopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == selected }) { devicePopup.selectItem(at: index) }
            updateInfo(); return
        }
        guard let config else { return }
        for (v, p) in config.versions.sorted(by: { $0.key < $1.key }) {
            devicePopup.addItem(withTitle: "\(v) — \(p.display_name)")
            devicePopup.lastItem?.representedObject = v
        }
        if let v = UserDefaults.standard.string(forKey: "LastVersion"),
           let idx = devicePopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == v }) {
            devicePopup.selectItem(at: idx)
        }
        updateInfo()
    }

    private var selectedDevice: DeviceRecord? {
        devices.first { $0.id.uuidString == devicePopup.selectedItem?.representedObject as? String }
    }
    private var selectedRoot: URL { selectedDevice.flatMap { library?.location($0.id) } ?? projectRoot }
    private var selectedVersion: String {
        selectedDevice?.version ?? (library == nil ? (devicePopup.selectedItem?.representedObject as? String) : nil) ?? "2.2.4"
    }

    private func updateInfo() {
        guard let config, let p = config.versions[selectedVersion] else { return }
        infoLabel.stringValue = """
        \(p.display_name)
        \(p.screen.width)x\(p.screen.height), \(p.family)
        QEMU \(p.qemu.cpu), \(p.qemu.memory_mb) MB, \(p.qemu.audio)
        """
        if let device = selectedDevice, let library {
            infoLabel.stringValue += "\nLast used: \(device.lastUsed.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) } ?? "Never")\nDevice storage: \(ByteCountFormatter.string(fromByteCount: library.storage(device), countStyle: .file))"
        }
    }

    private func wireInput() {
        display.onDown = { [weak self] x, y in self?.emulator?.touchDown(x: x, y: y) }
        display.onMove = { [weak self] x, y in self?.emulator?.touchMove(x: x, y: y) }
        display.onUp = { [weak self] in self?.emulator?.touchUp() }
        display.onKey = { [weak self] codes in self?.emulator?.sendKeys(codes) }
        display.onBack = { [weak self] in
            self?.emulator?.sendKeys(["esc"])
            self?.appendLog("back gesture → esc\n")
        }
        display.onFiles = { [weak self] urls in self?.installDropped(urls) }
        gestureArea.onHome = { [weak self] in
            self?.emulator?.sendKeys(["home"])
            self?.appendLog("gesture area tap → home\n")
        }
        gestureArea.onBack = { [weak self] in
            self?.emulator?.sendKeys(["esc"])
            self?.appendLog("gesture area back → esc\n")
        }
    }

    // MARK: - Actions

    @objc func deviceChanged() {
        display.cancelInput()
        UserDefaults.standard.set(selectedVersion, forKey: "LastVersion")
        updateInfo()
        guard let config, let p = config.versions[selectedVersion] else { return }
        display.deviceSize = CGSize(width: p.screen.width, height: p.screen.height)
        if let device = selectedDevice { UserDefaults.standard.set(device.id.uuidString, forKey: "SelectedDevice") }
        if let old = emulator {
            dropWaitingPackages("The device was changed, so the package was not installed.")
            devicePopup.isEnabled = false
            old.stop { [weak self] in self?.emulator = nil; self?.devicePopup.isEnabled = true }
        }
    }

    @objc func overlayChanged() {}

    @objc func frameChanged() {
        display.showDeviceFrame = frameCheck.state == .on
    }

    // Each change is announced only when the setting really changed: Preferences calls all three.
    @objc func networkChanged() {
        let changed = UserDefaults.standard.bool(forKey: "HostForwardsEnabled") != (networkCheck.state == .on)
        UserDefaults.standard.set(networkCheck.state == .on, forKey: "HostForwardsEnabled")
        if changed && deviceIsRunning() {
            tell("Port forwards: the change takes effect after Restart.")
        }
    }

    @objc func debugForwardsChanged() {
        let changed = UserDefaults.standard.bool(forKey: "DebugForwardsEnabled") != (debugForwardsCheck.state == .on)
        UserDefaults.standard.set(debugForwardsCheck.state == .on, forKey: "DebugForwardsEnabled")
        if changed && deviceIsRunning() {
            tell("Developer ports: the change takes effect after Restart.")
        }
    }

    @objc func offlineChanged() {
        let changed = (UserDefaults.standard.object(forKey: "OfflineMode") as? Bool ?? true) != (offlineCheck.state == .on)
        UserDefaults.standard.set(offlineCheck.state == .on, forKey: "OfflineMode")
        if changed && deviceIsRunning() {
            tell("Offline guest network: the change takes effect after Restart.")
        }
    }

    @objc func developerModeChanged() { developerShellChanged(announce: true) }

    /// Stores the developer shell setting and brings the command field in line with it.
    /// `announce` says that a running device needs a restart, which a restart already under way makes needless.
    private func developerShellChanged(announce: Bool) {
        let changed = UserDefaults.standard.bool(forKey: "DeveloperShellEnabled") != (devShellCheck.state == .on)
        UserDefaults.standard.set(devShellCheck.state == .on, forKey: "DeveloperShellEnabled")
        commandField.isEnabled = devShellCheck.state == .on
        commandField.placeholderString = devShellCheck.state == .on
            ? "guest shell command"
            : "Developer shell is disabled by default"
        if announce && changed && deviceIsRunning() {
            tell("Developer shell: the change takes effect after Restart.")
        }
    }
    /// Whether the developer shell is switched on in this window.
    var developerShellIsOn: Bool { devShellCheck.state == .on }
    var advancedSectionView: AdvancedSection { advanced }
    var sidebarView: NSView { sidebar }
    /// The status line's text, for tests.
    var statusText: String { statusLabel.stringValue }

    @objc func showPreferences() {
        let panel = NSStackView()
        panel.orientation = .vertical
        panel.alignment = .leading
        panel.spacing = 10
        panel.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)

        let dev = NSButton(checkboxWithTitle: "Enable developer root shell (your account only)",
                           target: nil, action: nil)
        dev.state = devShellCheck.state
        let net = NSButton(checkboxWithTitle: "Forward SSH (127.0.0.1:5522)",
                           target: nil, action: nil)
        net.state = networkCheck.state
        let offline = NSButton(checkboxWithTitle: "Offline guest network (blocks internet)",
                               target: nil, action: nil)
        offline.state = offlineCheck.state
        let scaleLabel = NSTextField(labelWithString: "Display scaling")
        let scale = NSPopUpButton(frame: .zero, pullsDown: false)
        scale.addItems(withTitles: ["Smooth (aspect fit)", "Integer (physical pixels)"])
        scale.selectItem(at: display.integerScaling ? 1 : 0)
        let hint = NSTextField(wrappingLabelWithString: "Developer access changes apply after the device restarts. The developer ports (Luna bus, debugger, HTTP) are under Advanced in the main window. Touch and snapshots do not require either service.")
        hint.font = NSFont.systemFont(ofSize: 10)
        hint.textColor = .secondaryLabelColor
        hint.maximumNumberOfLines = 4
        hint.preferredMaxLayoutWidth = 320
        panel.addArrangedSubview(dev)
        panel.addArrangedSubview(net)
        panel.addArrangedSubview(offline)
        panel.addArrangedSubview(scaleLabel)
        panel.addArrangedSubview(scale)
        panel.addArrangedSubview(hint)
        let updates = NSButton(checkboxWithTitle: WelcomeController.updatesTitle, target: nil, action: nil)
        updates.state = Welcome.checksForUpdates(stored: checkForUpdatesSetting) ? .on : .off
        let updatesHint = NSTextField(wrappingLabelWithString: "Asks GitHub for the list of releases when the app opens. Nothing is downloaded or installed, and nothing about you or your Mac is sent. Check for Updates… in the app menu always works.")
        updatesHint.font = NSFont.systemFont(ofSize: 10)
        updatesHint.textColor = .secondaryLabelColor
        updatesHint.maximumNumberOfLines = 3
        updatesHint.preferredMaxLayoutWidth = 320
        panel.addArrangedSubview(updates)
        panel.addArrangedSubview(updatesHint)
        panel.setFrameSize(NSSize(width: 360, height: panel.fittingSize.height))

        let alert = NSAlert()
        alert.messageText = "Preferences"
        alert.informativeText = "Classic webOS"
        alert.accessoryView = panel
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        guard runAlert(alert) == .alertFirstButtonReturn else { return }
        let checks = updates.state == .on
        if checks != Welcome.checksForUpdates(stored: checkForUpdatesSetting) {
            defaults.set(checks, forKey: Welcome.checkForUpdatesKey)
            welcome?.syncUpdatesCheck()
        }
        devShellCheck.state = dev.state
        networkCheck.state = net.state
        offlineCheck.state = offline.state
        display.integerScaling = scale.indexOfSelectedItem == 1
        UserDefaults.standard.set(display.integerScaling, forKey: "IntegerDisplayScaling")
        developerModeChanged()
        networkChanged()
        offlineChanged()
    }

    @objc func startEmulator() {
        display.cancelInput()
        guard !libraryBusy && setupController?.busy != true && welcome?.busy != true else { showError("Wait for setup or the device library operation to finish."); return }
        if deviceIsRunning() {
            tell("The device is already running; stop it first.")
            return
        }
        if library != nil && selectedDevice == nil { showSetup(); return }
        guard markUsed() else { return }
        let ver = selectedVersion
        do {
            if let library { try library.installRuntime(at: selectedRoot) }
            let e = try Emulator(root: selectedRoot, version: ver)
            e.delegate = self
            e.useTouchOverlay = overlayCheck.state == .on
            e.apply(guestOptions)
            e.audioBackend = "coreaudio"
            emulator = e
            if let p = config?.versions[ver] {
                display.deviceSize = CGSize(width: p.screen.width, height: p.screen.height)
            }
            didShowError = false
            clearNote()
            appendLog("starting webOS \(ver)…\n")
            setStatus("starting…")
            e.start()
        } catch {
            showError(error.localizedDescription)
        }
    }

    @objc func stopEmulator() {
        clearNote()
        dropWaitingPackages("The device was stopped, so the package was not installed.")
        emulator?.stop()
    }

    @objc func restartEmulator() {
        // A stopped device is simply started, with the same checks as Start.
        guard let e = emulator, e.running else { startEmulator(); return }
        display.cancelInput()
        guard markUsed() else { return }
        clearNote()
        e.restart(with: guestOptions)
    }

    private var guestOptions: GuestOptions {
        GuestOptions(hostForwards: networkCheck.state == .on,
                     developerShell: devShellCheck.state == .on,
                     offline: offlineCheck.state == .on,
                     debugForwards: debugForwardsCheck.state == .on)
    }

    /// Records that the selected device is being used and shows it straight away.
    private func markUsed() -> Bool {
        guard let library, var used = selectedDevice else { return true }
        used.lastUsed = Date()
        do { try library.save(used) } catch { showError(error.localizedDescription); return false }
        if let index = devices.firstIndex(where: { $0.id == used.id }) { devices[index] = used }
        updateInfo()
        return true
    }

    @objc func resetEmulator() {
        display.cancelInput()
        emulator?.reset()
    }

    @objc func takeScreenshot() {
        guard let e = emulator, e.running else {
            showError("Start the emulator first.")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let fmt = DateFormatter(); fmt.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "webos-\(selectedVersion)-\(fmt.string(from: Date())).png"
        panel.beginSheetModal(for: window!) { resp in
            guard resp == .OK, let url = panel.url else { return }
            do {
                try e.screenshot(to: url)
                self.appendLog("screenshot → \(url.path)\n")
                self.setStatus("screenshot saved")
            } catch {
                self.showError(error.localizedDescription)
            }
        }
    }

    @objc func toggleFullscreen() {
        window?.toggleFullScreen(nil)
    }

    @objc func saveSnapshot() {
        guard let e = emulator, e.running else { showError("Start the emulator first."); return }
        let name = snapshotField.stringValue.isEmpty ? "quick" : snapshotField.stringValue
        beginSnapshot()
        DispatchQueue.global().async {
            do {
                try e.saveSnapshot(name)
                DispatchQueue.main.async { self.snapshotsInFlight -= 1; self.appendLog("snapshot '\(name)' saved\n"); self.setStatus("snapshot saved") }
            } catch {
                DispatchQueue.main.async { self.snapshotsInFlight -= 1; self.lastOperationFailed = true; self.showError(error.localizedDescription) }
            }
        }
    }

    private func beginSnapshot() {
        if snapshotsInFlight == 0 { lastOperationFailed = false }
        snapshotsInFlight += 1
    }

    @objc func restoreSnapshot() {
        guard let e = emulator, e.running else { showError("Start the emulator first."); return }
        let name = snapshotField.stringValue.isEmpty ? "quick" : snapshotField.stringValue
        beginSnapshot()
        DispatchQueue.global().async {
            do {
                try e.restoreSnapshot(name)
                DispatchQueue.main.async { self.snapshotsInFlight -= 1; self.appendLog("snapshot '\(name)' restored\n"); self.setStatus("snapshot restored") }
            } catch {
                DispatchQueue.main.async { self.snapshotsInFlight -= 1; self.lastOperationFailed = true; self.showError(error.localizedDescription) }
            }
        }
    }

    @objc func listSnapshots() {
        guard let e = emulator, e.running else { showError("Start the emulator first."); return }
        DispatchQueue.global().async {
            let out = (try? e.listSnapshots()) ?? "unavailable\n"
            DispatchQueue.main.async { self.appendLog("snapshots:\n\(out)\n"); self.setStatus("snapshot list is in the Developer console (Advanced)") }
        }
    }

    @objc func quickSave() {
        guard let e = emulator, e.running else { showError("Start the emulator first."); return }
        setStatus("saving quick state…")
        beginSnapshot()
        e.saveQuickState { result in
            self.snapshotsInFlight -= 1
            switch result {
            case .success:
                self.appendLog("quick state saved\n")
                self.setStatus("quick state saved")
            case .failure(let err):
                self.lastOperationFailed = true
                self.showError(err.localizedDescription)
            }
        }
    }

    @objc func quickResume() {
        guard !libraryBusy && setupController?.busy != true && welcome?.busy != true else { showError("Wait for setup or the device library operation to finish."); return }
        // A damaged app says so before anything else: it could not have a snapshot to restore either.
        do { try requireIntact() } catch { showError(error.localizedDescription); return }
        if packageGuest()?.isBusy == true { tell("Wait for the current device operation, then try Quick Resume again."); return }
        if library != nil && selectedDevice == nil { showSetup(); return }
        if let e = emulator, e.running {
            clearNote()
            appendLog("quick resume: restoring snapshot…\n")
            setStatus("restoring snapshot…")
            e.quickResume()
            return
        }
        do {
            if let library { try library.installRuntime(at: selectedRoot) }
            let e = try Emulator(root: selectedRoot, version: selectedVersion)
            e.delegate = self
            e.useTouchOverlay = overlayCheck.state == .on
            e.apply(guestOptions)
            e.audioBackend = "coreaudio"
            emulator = e
            guard e.quickSnapshotAvailable() else {
                showError("No quick-resume snapshot for \(selectedVersion). Start it and use Quick Save first.")
                return
            }
            if let p = config?.versions[selectedVersion] {
                display.deviceSize = CGSize(width: p.screen.width, height: p.screen.height)
            }
            guard markUsed() else { return }
            didShowError = false
            clearNote()
            appendLog("quick resume: starting from snapshot (not a cold boot)…\n")
            setStatus("restoring snapshot…")
            e.start(resume: e.quickSnapshotName)
        } catch {
            showError(error.localizedDescription)
        }
    }

    @objc func runCommand() {
        let cmd = commandField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        commandField.stringValue = ""
        guard let e = emulator, e.running else { showError("Start the emulator first."); return }
        DispatchQueue.global().async {
            do {
                try e.runConsole(cmd)  // the command and its output arrive as log lines
            } catch {
                DispatchQueue.main.async { self.appendLog("error: \(error.localizedDescription)\n") }
            }
        }
    }

    @objc func clearConsole() {
        console.textStorage?.setAttributedString(NSAttributedString(string: ""))
    }

    @objc func showSetup() {
        guard !libraryBusy else { return }
        guard let library else { showError(setupFailure ?? "Open the complete application bundle to use guided setup. Developer mode uses the selected checkout."); return }
        if emulator?.isBusy == true || emulator?.running == true { showError("Stop the current device before running setup."); return }
        // Setup that began in the welcome window carries on there.
        if welcome?.busy == true { welcome?.present(); return }
        if setupController == nil {
            let setup = SetupController(library: library, downloader: downloader)
            setup.onCreated = { [weak self] record in
                UserDefaults.standard.set(record.id.uuidString, forKey: "SelectedDevice")
                self?.populateVersions(); self?.deviceChanged()
            }
            setupController = setup
        }
        Presentation.front(setupController?.window)
    }

    @objc func manageDevices() {
        guard !libraryBusy && setupController?.busy != true && welcome?.busy != true else { showError("Wait for setup or the device library operation to finish."); return }
        guard let library else { chooseProjectFolder(); return }
        guard emulator?.running != true && emulator?.isBusy != true else { showError("Stop the device before changing the library."); return }
        let alert = NSAlert(); alert.messageText = selectedDevice?.name ?? "Device Library"
        alert.informativeText = "Devices have independent application/settings storage. Shared original images are retained. Removed devices and factory resets are moved to private recovery folders. Duplicates copy current disk contents; running VM snapshots are not copied."
        let action = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
        action.addItems(withTitles: ["Rename", "Duplicate", "Factory Reset", "Remove Device", "Import Existing Project…", "Show Data Folder"])
        let field = NSTextField(string: selectedDevice?.name ?? "My webOS device")
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        let stack = NSStackView(views: [action, field]); stack.orientation = .vertical; stack.spacing = 10; stack.frame = NSRect(x: 0, y: 0, width: 300, height: 65)
        alert.accessoryView = stack; alert.addButton(withTitle: "Continue"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let choice = action.indexOfSelectedItem
        if choice == 4 { migrateProject(); return }
        if choice == 5 { NSWorkspace.shared.open(library.root); return }
        guard let device = selectedDevice else { showSetup(); return }
        if choice >= 2 {
            let confirm = NSAlert(); confirm.messageText = choice == 2 ? "Factory reset \(device.name)?" : "Remove \(device.name)?"
            confirm.informativeText = "The current device data will be preserved in a recovery folder under \(library.root.path). Other devices and shared images remain intact."
            confirm.addButton(withTitle: choice == 2 ? "Reset Device" : "Remove Device"); confirm.addButton(withTitle: "Cancel")
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
        }
        let editedName = field.stringValue
        libraryBusy = true
        devicePopup.isEnabled = false; setStatus("updating device library…")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                switch choice {
                case 0: var renamed = device; renamed.name = editedName; try library.save(renamed)
                case 1: let copy = try library.duplicate(device, name: editedName + " Copy"); UserDefaults.standard.set(copy.id.uuidString, forKey: "SelectedDevice")
                case 2: try library.reset(device)
                case 3: try library.remove(device)
                default: break
                }
                DispatchQueue.main.async { self.libraryBusy = false; self.emulator = nil; self.populateVersions(); self.devicePopup.isEnabled = true; self.setStatus("device library updated") }
            } catch { DispatchQueue.main.async { self.lastOperationFailed = true; self.libraryBusy = false; self.devicePopup.isEnabled = true; self.didShowError = false; self.showError(error.localizedDescription) } }
        }
    }

    private func migrateProject() {
        guard let library else { return }
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.message = "Choose an existing classic webOS project. Its original files will remain untouched. Import copies current disk contents; VM snapshots stay in the original project."
        guard panel.runModal() == .OK, let source = panel.url else { return }
        libraryBusy = true
        setStatus("importing existing profiles…"); devicePopup.isEnabled = false
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let imported = try library.migrate(from: source)
                DispatchQueue.main.async { self.libraryBusy = false; self.populateVersions(); self.devicePopup.isEnabled = true; self.setStatus("Imported \(imported) devices; original profiles preserved") }
            } catch { DispatchQueue.main.async { self.lastOperationFailed = true; self.libraryBusy = false; self.devicePopup.isEnabled = true; self.didShowError = false; self.showError(error.localizedDescription) } }
        }
    }

    @objc func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = projectRoot
        panel.beginSheetModal(for: window!) { resp in
            guard resp == .OK, let url = panel.url else { return }
            UserDefaults.standard.set(url.path, forKey: "ProjectRoot")
            self.tell("Project folder changed to \(url.path); quit and open the app again to use it.")
        }
    }

    @objc func showAbout() {
        let alert = NSAlert()
        alert.messageText = "Classic webOS \(ErrorAlert.appVersion)"
        alert.informativeText = """
        A native frontend for genuine Palm/HP webOS SDK images running under QEMU x86 TCG.

        Supported locally: webOS 1.4.5, 2.2.4 and 3.0.5.
        No vendor operating-system images are bundled or redistributed.

        Copyright © 2026 HEARTU2. This is free software under the
        GNU General Public License, version 3 only, with no warranty. The licence text
        is inside the application and with the source code.

        \(RuntimeDependencies.aboutTools(bundled: RuntimeDependencies.bundledTools != nil))
        Runtime data: \(library?.root.path ?? projectRoot.path)
        This local build is ad-hoc signed and not notarized.
        """
        alert.runModal()
    }

    /// Packages dropped on the display. With the developer shell off in the running guest the
    /// person is asked first; nothing is changed unless they agree.
    func installDropped(_ urls: [URL]) {
        guard let guest = packageGuest(), guest.running else { showError("Start the emulator first."); return }
        if !packagesWaitingForShell.isEmpty {
            packagesWaitingForShell += urls
            tell("The device is restarting with the developer shell on; the package will be installed when it is ready.")
            return
        }
        guard !guest.developerShellEnabled else { urls.forEach(install); return }
        guard !guest.isBusy else { tell("Wait for the current device operation, then drop the package again."); return }
        let names = urls.map(\.lastPathComponent).joined(separator: ", ")
        let alert = NSAlert()
        alert.messageText = "Turn on the developer shell?"
        alert.informativeText = "Installing \(names) needs the developer shell. It is a root shell inside the guest (the virtual webOS device, not your Mac) "
            + "and only your account on this Mac can reach it. "
            + "Turning it on restarts the device, so anything open in it is closed. The package is installed when the device is ready."
        alert.addButton(withTitle: "Turn On and Restart")
        alert.addButton(withTitle: "Cancel")
        guard runAlert(alert) == .alertFirstButtonReturn else {
            tell("The developer shell stays off; \(names) was not installed.")
            return
        }
        display.cancelInput()
        devShellCheck.state = .on
        developerShellChanged(announce: false)
        packagesWaitingForShell = urls
        appendLog("developer shell on; restarting the device to install \(names)…\n")
        setStatus("restarting with the developer shell…")
        guest.restart(with: guestOptions)
    }

    /// The guest is ready after a restart: install what was waiting for the shell.
    func guestBecameReady() {
        guard !packagesWaitingForShell.isEmpty else { return }
        let urls = packagesWaitingForShell
        packagesWaitingForShell = []
        urls.forEach(install)
    }

    /// The device failed to start: what was waiting is not installed, and the failure is reported as usual.
    func guestFailed(_ message: String) {
        dropWaitingPackages("The device did not come back, so the package was not installed.")
    }

    private func dropWaitingPackages(_ words: String) {
        guard !packagesWaitingForShell.isEmpty else { return }
        packagesWaitingForShell = []
        tell(words)
    }

    private func install(url: URL) {
        guard let e = packageGuest(), e.running else { showError("Start the emulator first."); return }
        appendLog("installing \(url.lastPathComponent)…\n")
        setStatus("installing \(url.lastPathComponent)…")
        e.installIPK(at: url) { result in
            switch result {
            case .success(let out):
                self.appendLog(out + "\n")
                self.setStatus("IPK installed")
            case .failure(let err):
                self.showError(err.localizedDescription)
            }
        }
    }

    // MARK: - EmulatorDelegate

    func emulator(_ e: Emulator, status: String) {
        setStatus(status)
        if status.contains("guest display active") { appendLog(status + "\n") }
    }

    func emulator(_ e: Emulator, log: String) {
        appendLog(log)
    }

    func emulator(_ e: Emulator, frame: CGImage, width: Int, height: Int) {
        display.setImage(frame, size: CGSize(width: width, height: height))
    }

    func emulator(_ e: Emulator, failed: String) {
        guestFailed(failed)
        appendLog("error: \(failed)\n")
        setStatus("error: \(failed)")
        showError(failed)
    }

    func emulator(_ e: Emulator, bootedIn seconds: Double) {
        appendLog(String(format: "guest ready in %.1f s\n", seconds))
        guestBecameReady()
    }

    func emulatorStop() { emulator?.stop() }
    var emulatorForTermination: Emulator? { emulator }

    // MARK: - Helpers

    /// An outcome the person must see: in the console, on the status line and in the note under the
    /// offline checkbox, which stays visible when the Advanced section (and so the console) is closed.
    private func tell(_ s: String) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.tell(s) }
            return
        }
        appendLog(s + "\n")
        setStatus(s)
        windowNote.stringValue = s
        windowNote.isHidden = false
    }

    /// The note no longer applies once the device is started, restarted or stopped.
    private func clearNote() {
        windowNote.stringValue = ""
        windowNote.isHidden = true
    }

    private func appendLog(_ s: String) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.appendLog(s) }
            return
        }
        appendConsole(s, to: console)
    }

    private func setStatus(_ s: String) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.setStatus(s) }
            return
        }
        statusLabel.stringValue = s
        statusLabel.toolTip = s  // the line is cut short in a narrow window
    }

    private func showError(_ s: String) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.showError(s) }
            return
        }
        if let onError { onError(s); return }
        guard !didShowError else { return }
        didShowError = true
        let alert = ErrorAlert.make(s)
        if let window, window.isVisible {
            alert.beginSheetModal(for: window) { response in
                self.didShowError = false
                ErrorAlert.handle(response, message: s)
            }
        } else {
            ErrorAlert.handle(alert.runModal(), message: s); didShowError = false
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillEnterFullScreen(_ notification: Notification) {
        sidebar.isHidden = true
        topBar.isHidden = true
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        sidebar.isHidden = false
        topBar.isHidden = false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard pendingOperation != nil else { return true }
        // Quitting asks first; the window stays until the work is finished.
        NSApp.terminate(nil)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        emulator?.stop()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if window?.firstResponder is NSTextView { return }
        window?.makeFirstResponder(display)
    }
}
