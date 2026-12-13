// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

// Native download/import flow (downloads run through ImageDownloader); all image conversion runs in the private Sources root.
final class SetupController: NSWindowController {
    private let library: DeviceLibrary
    private let version = NSPopUpButton()
    private let name = NSTextField(string: "My webOS device")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let importButton = NSButton(title: "Import SDK Archive…", target: nil, action: nil)
    private let downloadButton = NSButton(title: "Download Images…", target: nil, action: nil)
    private let deleteButton = NSButton(title: "Delete Downloaded Files…", target: nil, action: nil)
    private let detailsButton = NSButton(title: "Copy Details", target: nil, action: nil)
    private let createButton = NSButton(title: "Create Device", target: nil, action: nil)
    private let blocked = NSTextField(wrappingLabelWithString: "")
    private let heading = NSTextField(labelWithString: "Create a virtual webOS device")
    private let intro: NSTextField
    private let moreRow = NSStackView()
    private var templateReady = false
    private let sourceButton = NSButton(title: "Image Sources…", target: nil, action: nil)
    private let dependenciesButton = NSButton(title: "Dependencies…", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel Download", target: nil, action: nil)
    private let downloader: ImageDownloader
    private var details: String?
    private(set) var busy = false
    private(set) var failed = false
    /// A download can be cancelled safely; preparation and creation cannot.
    var downloading: Bool { busy && cancelButton.isEnabled }
    var onCreated: ((DeviceRecord) -> Void)?
    /// The window's whole content. The welcome window shows it in place of this window's own.
    let content = NSView()
    /// Why the tools cannot be used, or nil. Tests replace it.
    var dependencyProblem: () -> String? = { RuntimeDependencies.problem }
    /// Verifies and prepares one downloaded or kept archive. Tests replace it.
    var prepareImage: (String, DeviceLibrary.ArchiveSource) throws -> Void
    /// The shorter layout the welcome window uses: no heading, name or maintenance buttons.
    var guided = false { didSet { applyGuided() } }
    /// Called whenever what the window shows or allows has changed (busy, cancellable, failed).
    var onStateChange: (() -> Void)?
    /// Called after an archive has been verified and its template prepared.
    var onPrepared: (() -> Void)?
    /// Shows an alert and returns the button chosen. Tests replace it to read the alert without showing it.
    var runAlert: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    init(library: DeviceLibrary, downloader: ImageDownloader? = nil) {
        self.library = library
        self.downloader = downloader ?? ImageDownloader(sources: library.sources)
        prepareImage = { v, source in
            let p = try ConfigLoader.paths(root: library.sources, version: v)
            try library.prepareArchive(p.ova, version: v, source: source)
        }
        intro = NSTextField(wrappingLabelWithString: "")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 610, height: 580), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Set Up Classic webOS"; window.center()
        super.init(window: window)
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        intro.stringValue = "The original Palm/HP images are not part of this app. Choose Download Images… and the app shows where they come from and how big they are, and fetches them only after you agree. Or choose Import SDK Archive… to use a file you already have. At least 5 GB of free storage is required. " + (RuntimeDependencies.bundledTools == nil
            ? "Dependencies are detected; this app never installs system software."
            : "The tools it needs are inside the app; nothing else has to be installed.")
        intro.preferredMaxLayoutWidth = 550
        for v in (try? ConfigLoader.load(root: library.sources).versions.keys.sorted()) ?? [] { version.addItem(withTitle: v) }
        version.selectItem(withTitle: "2.2.4"); version.target = self; version.action = #selector(refresh)
        name.placeholderString = "Device name"
        importButton.target = self; importButton.action = #selector(importArchive)
        downloadButton.target = self; downloadButton.action = #selector(downloadArchive)
        createButton.target = self; createButton.action = #selector(createDevice)
        cancelButton.target = self; cancelButton.action = #selector(cancelDownload); cancelButton.isEnabled = false
        dependenciesButton.target = self; dependenciesButton.action = #selector(showDependencies)
        sourceButton.target = self; sourceButton.action = #selector(openSource)
        blocked.font = .systemFont(ofSize: 12, weight: .semibold); blocked.preferredMaxLayoutWidth = 550; blocked.isHidden = true
        deleteButton.target = self; deleteButton.action = #selector(deleteDownloaded)
        detailsButton.target = self; detailsButton.action = #selector(copyDetails); detailsButton.isHidden = true
        let row = NSStackView(views: [importButton, downloadButton, sourceButton]); row.spacing = 8
        let more = moreRow; more.setViews([deleteButton, dependenciesButton, detailsButton], in: .leading); more.spacing = 8
        let bottom = NSStackView(views: [cancelButton, createButton]); bottom.spacing = 8
        progress.isIndeterminate = true; progress.style = .bar
        status.font = .monospacedSystemFont(ofSize: 11, weight: .regular); status.preferredMaxLayoutWidth = 550
        let stack = NSStackView(views: [heading, intro, version, name, row, more, progress, status, blocked, bottom])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = content
        content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24), stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24), progress.widthAnchor.constraint(equalTo: stack.widthAnchor), status.widthAnchor.constraint(equalTo: stack.widthAnchor), blocked.widthAnchor.constraint(equalTo: stack.widthAnchor)])
        bottomPin = stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    private var bottomPin: NSLayoutConstraint!
    private var selectedVersion: String { version.titleOfSelectedItem ?? "2.2.4" }
    /// Chooses the version to set up (the welcome window asks the person first).
    func select(version v: String) { version.selectItem(withTitle: v); refresh() }
    private func applyGuided() {
        for view in [heading, intro, version, name] as [NSView] { view.isHidden = guided }
        sourceButton.isHidden = guided; deleteButton.isHidden = guided
        // Plain words in the usual type, not the log-style text of the New Device window.
        status.font = guided ? .systemFont(ofSize: NSFont.systemFontSize) : .monospacedSystemFont(ofSize: 11, weight: .regular)
        // The content then sizes itself to what it holds.
        bottomPin.isActive = guided
        refresh()
    }
    private func config(_ v: String) throws -> VersionProfile { try ConfigLoader.paths(root: library.sources, version: v).profile }
    @objc private func refresh() {
        guard !busy else { return }
        let paths = try? ConfigLoader.paths(root: library.sources, version: selectedVersion)
        let ready = paths.map { fileExists($0.devDisk) } ?? false
        templateReady = ready
        let hasDownload = paths?.profile.ova_url != nil
        downloadButton.isEnabled = !busy && hasDownload && !ready
        deleteButton.isEnabled = !busy
        let needs = paths?.profile.boot_iso_version.flatMap { $0 == selectedVersion ? nil : $0 }
        let both = needs.map { "\nwebOS \(selectedVersion) also needs the \($0) image. Both are downloaded together after one confirmation." } ?? ""
        if ready {
            status.stringValue = "Compatibility template ready. Create an independent device."
        } else if hasDownload {
            status.stringValue = "Choose Download Images… to see where webOS \(selectedVersion) comes from and how big it is, then agree or cancel. Or import an archive you are entitled to use." + both
        } else {
            status.stringValue = "Import an archive you are entitled to use for webOS \(selectedVersion). The expected SHA-256 is shown in the documentation." + both
        }
        // A damaged app says why nothing can be created, instead of showing a bare disabled button.
        let problem = dependencyProblem()
        blocked.stringValue = problem.map { "Setup cannot go on yet. " + $0 } ?? ""
        blocked.isHidden = problem == nil
        dependenciesButton.isHidden = guided && problem == nil
        createButton.isEnabled = ready && problem == nil
        syncGuided()
    }
    /// In the guided layout a control that cannot be used now is not shown at all.
    private func syncGuided() {
        defer { onStateChange?() }
        guard guided else { cancelButton.isHidden = false; createButton.isHidden = false; moreRow.isHidden = false; return }
        cancelButton.isHidden = !cancelButton.isEnabled
        createButton.isHidden = !(templateReady || busy)
        moreRow.isHidden = dependenciesButton.isHidden && detailsButton.isHidden
    }
    /// The tools window: which tools are in use, and the ways to change them.
    static func dependenciesAlert(report: String, inUse: [String], bundled: Bool, hasChosenFolder: Bool) -> NSAlert {
        let alert = NSAlert(); alert.messageText = "Runtime Dependencies"
        alert.informativeText = inUse.joined(separator: "\n") + "\n\n" + report + "\n\n" + (!bundled
            ? "Supported external tools: QEMU 11.1.x, Python 3.12 or later, e2fsprogs 1.47.x. Sources: qemu.org/download, python.org/downloads, e2fsprogs.sourceforge.net. QEMU includes its own firmware. Choose an existing tools folder or obtain the tools from their official providers. Homebrew users can install qemu, python and e2fsprogs separately. No installation runs here."
            : "This app carries QEMU, Python and the disk tools it needs, so nothing else has to be installed. A tools or firmware folder chosen here is used instead of the app's own, and Use Built-in Tools goes back to the app's own. No installation runs here.")
        alert.addButton(withTitle: "Choose Tools Folder…"); alert.addButton(withTitle: "Choose Firmware Folder…")
        if hasChosenFolder { alert.addButton(withTitle: bundled ? "Use Built-in Tools" : "Forget Chosen Folders") }
        alert.addButton(withTitle: "Done")
        return alert
    }
    @objc private func showDependencies() {
        let alert = Self.dependenciesAlert(report: RuntimeDependencies.report, inUse: RuntimeDependencies.inUse,
                                           bundled: RuntimeDependencies.bundledTools != nil, hasChosenFolder: RuntimeDependencies.hasChosenFolder())
        let position = runAlert(alert).rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let choice = alert.buttons.indices.contains(position) ? alert.buttons[position].title : "Done"
        if choice == "Choose Tools Folder…" || choice == "Choose Firmware Folder…" {
            let tools = choice == "Choose Tools Folder…"
            let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
            panel.message = tools ? "Choose the folder containing executable tools." : "Choose QEMU's complete share/qemu directory, including bios-256k.bin and vgabios-stdvga.bin."
            if panel.runModal() == .OK, let url = panel.url { UserDefaults.standard.set(url.path, forKey: tools ? "DependencyDirectory" : "FirmwareDirectory") }
        } else if choice == "Use Built-in Tools" || choice == "Forget Chosen Folders" {
            RuntimeDependencies.useBuiltInTools()
        }
        refresh()
    }
    @objc private func openSource() {
        let paths = try? ConfigLoader.paths(root: library.sources, version: selectedVersion)
        var versions = [selectedVersion]
        if let dependency = paths?.profile.boot_iso_version, dependency != selectedVersion { versions.insert(dependency, at: 0) }
        let links = versions.compactMap { v in (try? config(v))?.ova_url.map { "webOS \(v): \($0)" } }
        let alert = NSAlert()
        alert.messageText = "Where the images come from"
        alert.informativeText = (links.isEmpty ? "No download link is listed for this version." : links.joined(separator: "\n\n"))
            + "\n\nThese are independent third-party hosts, not HP, Palm or LG services. A link may pass you on to the storage servers of those hosts. Nothing is fetched until you choose Download Images… and agree.\n\n" + DownloadCopy.importAlternative
        alert.addButton(withTitle: "Close"); alert.addButton(withTitle: "Copy Links")
        if alert.runModal() == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(links.joined(separator: "\n"), forType: .string)
        }
    }
    private func setBusy(_ value: Bool) {
        busy = value; if value { failed = false; details = nil; detailsButton.isHidden = true }; version.isEnabled = !value; importButton.isEnabled = !value; downloadButton.isEnabled = !value
        createButton.isEnabled = !value; name.isEnabled = !value; deleteButton.isEnabled = !value
        if !value { cancelButton.isEnabled = false }
        if value { progress.startAnimation(nil) } else { progress.stopAnimation(nil); refresh() }
        syncGuided()
    }
    private func validateSpace() throws {
        let attrs = try FileManager.default.attributesOfFileSystem(forPath: library.root.path)
        guard (attrs[.systemFreeSize] as? NSNumber)?.int64Value ?? 0 >= 5_000_000_000 else { throw RuntimeError(message: "Free at least 5 GB on the application data volume and try again.") }
        if let problem = dependencyProblem() { throw RuntimeError(message: problem) }
    }
    @objc private func importArchive() {
        do { try validateSpace() } catch { failure(error); return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.message = "Select the original SDK .ova or .zip archive. Its SHA-256 must match the selected OS profile."
        if panel.runModal() == .OK, let url = panel.url { prepareArchive(url, version: selectedVersion, source: .imported) }
    }
    /// Asks first, then fetches what is missing. A dependency (the 2.2.4 image 1.4.5 boots from)
    /// is fetched and prepared before the image that needs it.
    @objc private func downloadArchive() {
        do { try validateSpace() } catch { failure(error); return }
        let v = selectedVersion
        setBusy(true); progress.isIndeterminate = true; status.stringValue = "Checking what needs to be downloaded…"
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let paths = try ConfigLoader.paths(root: self.library.sources, version: v)
                let planned = try self.downloader.plan(v)
                let dependency = paths.profile.boot_iso_version
                let steps = DownloadSteps.make(version: v, dependency: dependency, dependencyNeedsPreparing: !fileExists(paths.bootISO), planned: planned)
                DispatchQueue.main.async { self.confirm(steps: steps, planned: planned) }
            } catch { DispatchQueue.main.async { self.failure(error) } }
        }
    }
    private func confirm(steps: DownloadSteps, planned: [PlannedImage]) {
        if !planned.isEmpty {
            guard runAlert(Self.consentAlert(planned)) == .alertFirstButtonReturn else {
                setBusy(false); status.stringValue = "Nothing was downloaded."; return
            }
        }
        startDownload(steps: steps, fresh: steps.fetch)
    }
    static func consentAlert(_ planned: [PlannedImage]) -> NSAlert {
        let alert = NSAlert(); alert.messageText = DownloadCopy.consentTitle
        alert.informativeText = DownloadCopy.consentText(planned)
        alert.addButton(withTitle: "Download"); alert.addButton(withTitle: "Cancel")
        return alert
    }
    static func failureAlert(_ error: DownloadFailure) -> NSAlert {
        let alert = NSAlert(); alert.alertStyle = .warning
        alert.messageText = "The download did not finish"
        alert.informativeText = error.message + "\n\n" + DownloadCopy.importAlternative + " Use Copy Details in the window for the technical details."
        alert.addButton(withTitle: "Retry"); alert.addButton(withTitle: "Import SDK Archive…"); alert.addButton(withTitle: "Close")
        return alert
    }
    static func deleteAlert() -> NSAlert {
        let alert = NSAlert(); alert.messageText = DownloadCopy.deleteConfirm
        alert.informativeText = "This removes the image files the app keeps in its own images folder: downloaded archives, unfinished downloads and archives you imported. Devices and ready templates stay as they are. You can download or import the images again."
        alert.addButton(withTitle: "Delete"); alert.addButton(withTitle: "Cancel")
        return alert
    }
    private func startDownload(steps plan: DownloadSteps, fresh: Set<String>) {
        let steps = plan.order
        cancelButton.isEnabled = true; syncGuided()
        progress.isIndeterminate = false; progress.minValue = 0; progress.maxValue = 100; progress.doubleValue = 0
        status.stringValue = fresh.isEmpty ? "Everything needed is already on this Mac. Preparing…" : "Starting the download…"
        downloader.start(steps, fetching: plan.fetch, event: { [weak self] event in self?.handle(event, steps: steps) }, prepare: { [weak self] v in
            DispatchQueue.main.async { self?.status.stringValue = "Verifying and preparing webOS \(v)… This can take a few minutes. Cancel takes effect after this step." }
            try self?.prepareImage(v, fresh.contains(v) ? .downloaded : .existing)
        }, finished: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.setBusy(false); self.status.stringValue = "Verified archive and compatibility template ready. Enter a name and create your device."
                self.onPrepared?()
            case .failure(let error) where error is DownloadCancelled:
                self.setBusy(false); self.status.stringValue = "Download cancelled. What was received is kept, and a later download carries on from there."
            case .failure(let error as DownloadFailure):
                self.downloadFailed(error)
            case .failure(let error):
                self.failure(error)
            }
        })
    }
    private func handle(_ event: DownloadEvent, steps: [String]) {
        switch event {
        case let .progress(v, bytes, total):
            progress.isIndeterminate = false
            if total > 0 { progress.doubleValue = Double(bytes) / Double(total) * 100 }
            status.stringValue = DownloadCopy.progressText(event, position: (steps.firstIndex(of: v) ?? 0) + 1, count: steps.count) ?? ""
        case let .retry(v, attempt):
            status.stringValue = "The connection to the download host failed for webOS \(v). Trying again (attempt \(attempt) of 3)…"
        case let .done(v, _):
            status.stringValue = "webOS \(v) downloaded and checked."
        case .failed:
            break
        }
    }
    private func downloadFailed(_ error: DownloadFailure) {
        setBusy(false); failed = true
        let technical = "webOS \(error.version), \(error.code): \(error.message)"
        details = technical; detailsButton.isHidden = false; syncGuided()
        status.stringValue = error.message + "\nYour existing devices have been preserved."
        switch runAlert(Self.failureAlert(error)) {
        case .alertFirstButtonReturn: downloadArchive()
        case .alertSecondButtonReturn: importArchive()
        default: break
        }
    }
    @objc private func copyDetails() {
        guard let details else { return }
        ErrorAlert.copy(ErrorAlert.details(details))
    }
    /// Stops a running download. What was received is kept; the quit handling and the Cancel button both call this.
    @objc func cancelDownload() {
        guard busy else { return }
        cancelButton.isEnabled = false
        status.stringValue = "Cancelling…"
        downloader.cancel()
    }
    @objc private func deleteDownloaded() {
        guard !busy else { return }
        guard runAlert(Self.deleteAlert()) == .alertFirstButtonReturn else { return }
        setBusy(true); progress.isIndeterminate = true; status.stringValue = "Deleting downloaded files…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try self.downloader.clear() }
            DispatchQueue.main.async {
                switch result {
                case .success(let removed):
                    self.setBusy(false)
                    self.status.stringValue = removed.isEmpty ? "There were no downloaded files to delete." : "Deleted \(removed.count) downloaded file\(removed.count == 1 ? "" : "s"). Your devices are not affected."
                case .failure(let error): self.failure(error)
                }
            }
        }
    }
    private func prepareArchive(_ archive: URL, version v: String, source: DeviceLibrary.ArchiveSource) {
        setBusy(true); cancelButton.isEnabled = false; progress.isIndeterminate = true; status.stringValue = "Verifying SHA-256 and preparing compatibility overlay…"
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try self.library.prepareArchive(archive, version: v, source: source)
                DispatchQueue.main.async { self.setBusy(false); self.status.stringValue = "Verified archive and compatibility template ready. Enter a name and create your device."; self.onPrepared?() }
            } catch { DispatchQueue.main.async { self.failure(error) } }
        }
    }
    @objc func createDevice() {
        do { try validateSpace() } catch { failure(error); return }
        let v = selectedVersion, deviceName = name.stringValue
        setBusy(true); status.stringValue = "Creating independent device storage…"
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let device = try self.library.create(name: deviceName, version: v)
                DispatchQueue.main.async { self.setBusy(false); self.onCreated?(device); self.close() }
            } catch { DispatchQueue.main.async { self.failure(error) } }
        }
    }
    private func failure(_ error: Error) {
        setBusy(false); failed = true
        details = error.localizedDescription; detailsButton.isHidden = false; syncGuided()
        status.stringValue = error.localizedDescription + "\nYour existing devices have been preserved. Correct the problem and retry."
        // The status line alone is easy to miss, most of all in the guided flow, where it can end with no device.
        let message = error.localizedDescription
        ErrorAlert.handle(runAlert(ErrorAlert.make(message)), message: message)
    }
}
