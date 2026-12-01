// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

final class MainWindowController: NSWindowController, NSWindowDelegate, EmulatorDelegate {
    private let projectRoot: URL
    private var library: DeviceLibrary?
    private var devices: [DeviceRecord] = []
    private var setupController: SetupController?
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
    private let networkCheck = NSButton(checkboxWithTitle: "Host port forwards (SSH/novacom)", target: nil, action: nil)
    private let devShellCheck = NSButton(checkboxWithTitle: "Developer root shell", target: nil, action: nil)
    private let offlineCheck = NSButton(checkboxWithTitle: "Offline guest network (blocks internet)", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "idle")
    private let infoLabel = NSTextField(labelWithString: "")
    private let console = NSTextView()
    private let commandField = NSTextField()
    private let snapshotField = NSTextField()
    private let display = DisplayView()
    private let gestureArea = GestureAreaView()
    private var sidebar: NSView!
    private var mainStack: NSStackView!
    private var topBar: NSStackView!

    init(root: URL) {
        let installed = DeviceLibrary.bundledRuntime != nil && ProcessInfo.processInfo.environment["WEBOS_ROOT"] == nil
        self.projectRoot = installed ? DeviceLibrary.defaultRoot.appendingPathComponent("Sources") : root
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
        appendLog("Classic webOS emulator frontend\ndata: \(root.path)\n")
        if let setupFailure { appendLog("Setup error: \(setupFailure)\n") }
        let recovered = library?.recoveryNotes ?? []
        for note in recovered { appendLog(note + "\n") }
        if !recovered.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.showRecoveryNotes(recovered) }
        } else if library != nil && devices.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.showSetup() }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Unfinished work

    /// Work that quitting now would cut short, or nil when it is safe to quit.
    var pendingOperation: String? {
        if libraryBusy { return "The device library is still being updated." }
        if downloading { return "An image download is still running." }
        if setupController?.busy == true { return "Device setup is still running." }
        if snapshotsInFlight > 0 { return "A snapshot is still being saved or restored." }
        return nil
    }
    var downloading: Bool { setupController?.downloading == true }
    var operationFailed: Bool { lastOperationFailed || setupController?.failed == true }
    func cancelDownload() { setupController?.cancelDownload() }

    private func showRecoveryNotes(_ notes: [String]) {
        let alert = NSAlert()
        alert.messageText = "An earlier operation did not finish"
        alert.informativeText = notes.joined(separator: "\n\n") + "\n\nNothing was deleted."
        alert.addButton(withTitle: "OK")
        if let window { alert.beginSheetModal(for: window) { _ in if self.devices.isEmpty { self.showSetup() } } }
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
        let setupButton = button("New Device…", #selector(showSetup))
        topBar = NSStackView(views: [devicePopup, libraryButton, setupButton, frameCheck, start, stop, restart, shot, full, statusLabel])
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

        content.addSubview(topBar)
        content.addSubview(mainStack)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: content.topAnchor, constant: 28),
            topBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            mainStack.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            mainStack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            mainStack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            mainStack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    private func buildSidebar() -> NSView {
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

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
        offlineCheck.toolTip = "Stops the guest opening network connections. Touch, package installation and enabled port forwards still work."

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
        let quickRow = NSStackView(views: [quickSave, quickResume])
        quickRow.orientation = .horizontal
        quickRow.spacing = 6
        let quickHint = NSTextField(labelWithString: "Quick resume restores the exact VM state; it is not a fast cold boot.")
        quickHint.textColor = .tertiaryLabelColor
        quickHint.font = NSFont.systemFont(ofSize: 10)
        quickHint.maximumNumberOfLines = 2
        quickHint.preferredMaxLayoutWidth = 320

        let dropLabel = NSTextField(labelWithString: "Drop an .ipk on the display to install it (developer shell required).")
        dropLabel.textColor = .tertiaryLabelColor
        dropLabel.font = NSFont.systemFont(ofSize: 11)
        dropLabel.maximumNumberOfLines = 0

        let consoleLabel = NSTextField(labelWithString: "Developer console")
        consoleLabel.font = NSFont.boldSystemFont(ofSize: 12)

        configureConsole(console)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = console
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true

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

        let stack = NSStackView(views: [infoLabel, devShellCheck, networkCheck, offlineCheck, snapLabel, snapRow, quickRow, quickHint,
                                        dropLabel, consoleLabel, scroll, cmdRow])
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
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24),
            snapRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -24),
            cmdRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24),
        ])
        // let the console absorb extra vertical space
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        scroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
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
            do { devices = try library.records(); for warning in library.recordWarnings { appendLog(warning + "\n") } } catch { showError(error.localizedDescription); return }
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
        display.onFiles = { [weak self] urls in
            for u in urls { self?.install(url: u) }
        }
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
            devicePopup.isEnabled = false
            old.stop { [weak self] in self?.emulator = nil; self?.devicePopup.isEnabled = true }
        }
    }

    @objc func overlayChanged() {}

    @objc func frameChanged() {
        display.showDeviceFrame = frameCheck.state == .on
    }

    @objc func networkChanged() {
        UserDefaults.standard.set(networkCheck.state == .on, forKey: "HostForwardsEnabled")
        if emulator?.running == true {
            appendLog("network forward change applies after Restart\n")
        }
    }

    @objc func offlineChanged() {
        UserDefaults.standard.set(offlineCheck.state == .on, forKey: "OfflineMode")
        if emulator?.running == true {
            appendLog("offline mode applies after Restart\n")
        }
    }

    @objc func developerModeChanged() {
        UserDefaults.standard.set(devShellCheck.state == .on, forKey: "DeveloperShellEnabled")
        commandField.isEnabled = devShellCheck.state == .on
        commandField.placeholderString = devShellCheck.state == .on
            ? "guest shell command"
            : "Developer shell is disabled by default"
        if emulator?.running == true {
            appendLog("developer shell change applies after Restart\n")
        }
    }

    @objc func showPreferences() {
        let panel = NSStackView()
        panel.orientation = .vertical
        panel.alignment = .leading
        panel.spacing = 10
        panel.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)

        let dev = NSButton(checkboxWithTitle: "Enable developer root shell (your account only)",
                           target: nil, action: nil)
        dev.state = devShellCheck.state
        let net = NSButton(checkboxWithTitle: "Forward SSH, Luna bus and legacy service ports",
                           target: nil, action: nil)
        net.state = networkCheck.state
        let offline = NSButton(checkboxWithTitle: "Offline guest network (blocks internet)",
                               target: nil, action: nil)
        offline.state = offlineCheck.state
        let scaleLabel = NSTextField(labelWithString: "Display scaling")
        let scale = NSPopUpButton(frame: .zero, pullsDown: false)
        scale.addItems(withTitles: ["Smooth (aspect fit)", "Integer (physical pixels)"])
        scale.selectItem(at: display.integerScaling ? 1 : 0)
        let hint = NSTextField(labelWithString: "Developer access changes apply after the device restarts. Touch and snapshots do not require either service.")
        hint.font = NSFont.systemFont(ofSize: 10)
        hint.textColor = .secondaryLabelColor
        hint.maximumNumberOfLines = 2
        hint.preferredMaxLayoutWidth = 320
        panel.addArrangedSubview(dev)
        panel.addArrangedSubview(net)
        panel.addArrangedSubview(offline)
        panel.addArrangedSubview(scaleLabel)
        panel.addArrangedSubview(scale)
        panel.addArrangedSubview(hint)
        panel.frame = NSRect(x: 0, y: 0, width: 360, height: 150)

        let alert = NSAlert()
        alert.messageText = "Preferences"
        alert.informativeText = "Classic webOS"
        alert.accessoryView = panel
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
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
        guard !libraryBusy && setupController?.busy != true else { showError("Wait for setup or the device library operation to finish."); return }
        if emulator?.running == true || emulator?.isBusy == true {
            appendLog("device is active; stop it first\n")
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
            appendLog("starting webOS \(ver)…\n")
            setStatus("starting…")
            e.start()
        } catch {
            showError(error.localizedDescription)
        }
    }

    @objc func stopEmulator() {
        emulator?.stop()
    }

    @objc func restartEmulator() {
        // A stopped device is simply started, with the same checks as Start.
        guard let e = emulator, e.running else { startEmulator(); return }
        display.cancelInput()
        guard markUsed() else { return }
        e.restart(with: guestOptions)
    }

    private var guestOptions: GuestOptions {
        GuestOptions(hostForwards: networkCheck.state == .on,
                     developerShell: devShellCheck.state == .on,
                     offline: offlineCheck.state == .on)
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
            DispatchQueue.main.async { self.appendLog("snapshots:\n\(out)\n") }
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
        guard !libraryBusy && setupController?.busy != true else { showError("Wait for setup or the device library operation to finish."); return }
        if library != nil && selectedDevice == nil { showSetup(); return }
        if emulator?.isBusy == true { appendLog("Wait for the current device operation.\n"); return }
        if let e = emulator, e.running {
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
        if setupController == nil {
            let setup = SetupController(library: library)
            setup.onCreated = { [weak self] record in
                UserDefaults.standard.set(record.id.uuidString, forKey: "SelectedDevice")
                self?.populateVersions(); self?.deviceChanged()
            }
            setupController = setup
        }
        setupController?.showWindow(nil); setupController?.window?.makeKeyAndOrderFront(nil)
    }

    @objc func manageDevices() {
        guard !libraryBusy && setupController?.busy != true else { showError("Wait for setup or the device library operation to finish."); return }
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
            self.appendLog("project folder changed to \(url.path); relaunch the app to use it\n")
        }
    }

    @objc func showAbout() {
        let alert = NSAlert()
        alert.messageText = "Classic webOS 0.1.0"
        alert.informativeText = """
        A native frontend for genuine Palm/HP webOS SDK images running under QEMU x86 TCG.

        Supported locally: webOS 1.4.5, 2.2.4 and 3.0.5.
        No vendor operating-system images are bundled or redistributed.

        Copyright © 2026 HEARTU2. This is free software under the
        GNU General Public License, version 3 only, with no warranty. The licence text
        is inside the application and with the source code.

        QEMU and filesystem tools are external dependencies. Their providers retain their original licenses.
        Runtime data: \(library?.root.path ?? projectRoot.path)
        This local build is ad-hoc signed and not notarized.
        """
        alert.runModal()
    }

    private func install(url: URL) {
        guard let e = emulator, e.running else { showError("Start the emulator first."); return }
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
        appendLog("error: \(failed)\n")
        setStatus("error: \(failed)")
        showError(failed)
    }

    func emulator(_ e: Emulator, bootedIn seconds: Double) {
        appendLog(String(format: "guest ready in %.1f s\n", seconds))
    }

    func emulatorStop() { emulator?.stop() }
    var emulatorForTermination: Emulator? { emulator }

    // MARK: - Helpers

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
    }

    private func showError(_ s: String) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.showError(s) }
            return
        }
        guard !didShowError else { return }
        didShowError = true
        let alert = NSAlert()
        alert.messageText = "webOS emulator"
        alert.informativeText = s
        alert.alertStyle = .warning
        if let window, window.isVisible {
            alert.beginSheetModal(for: window) { _ in self.didShowError = false }
        } else {
            alert.runModal(); didShowError = false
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
