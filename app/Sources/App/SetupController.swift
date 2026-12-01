// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

// Native download/import flow; all image conversion runs in the private Sources root.
final class SetupController: NSWindowController, URLSessionDownloadDelegate {
    private let library: DeviceLibrary
    private let version = NSPopUpButton()
    private let name = NSTextField(string: "My webOS device")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let importButton = NSButton(title: "Import SDK Archive…", target: nil, action: nil)
    private let downloadButton = NSButton(title: "Download Archive", target: nil, action: nil)
    private let createButton = NSButton(title: "Create Device", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel Download", target: nil, action: nil)
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private(set) var busy = false
    private(set) var failed = false
    /// A download can be cancelled safely; preparation and creation cannot.
    var downloading: Bool { busy && cancelButton.isEnabled }
    var onCreated: ((DeviceRecord) -> Void)?
    init(library: DeviceLibrary) {
        self.library = library
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 610, height: 500), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Set Up Classic webOS"; window.center()
        super.init(window: window)
        let heading = NSTextField(labelWithString: "Create a virtual webOS device")
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        let intro = NSTextField(wrappingLabelWithString: "Original Palm/HP SDK images are acquired separately. Import an archive you are entitled to use. For 2.2.4 and 3.0.5 the app can also fetch the community archive listed in the documentation; 1.4.5 is import-only. At least 5 GB of free storage is required. Dependencies are detected; this app never installs system software.")
        intro.preferredMaxLayoutWidth = 550
        for v in (try? ConfigLoader.load(root: library.sources).versions.keys.sorted()) ?? [] { version.addItem(withTitle: v) }
        version.selectItem(withTitle: "2.2.4"); version.target = self; version.action = #selector(refresh)
        name.placeholderString = "Device name"
        importButton.target = self; importButton.action = #selector(importArchive)
        downloadButton.target = self; downloadButton.action = #selector(downloadArchive)
        createButton.target = self; createButton.action = #selector(createDevice)
        cancelButton.target = self; cancelButton.action = #selector(cancelDownload); cancelButton.isEnabled = false
        let dependencies = NSButton(title: "Dependencies…", target: self, action: #selector(showDependencies))
        let source = NSButton(title: "View Archive Source", target: self, action: #selector(openSource))
        let row = NSStackView(views: [importButton, downloadButton, source]); row.spacing = 8
        let bottom = NSStackView(views: [dependencies, cancelButton, createButton]); bottom.spacing = 8
        progress.isIndeterminate = true; progress.style = .bar
        status.font = .monospacedSystemFont(ofSize: 11, weight: .regular); status.preferredMaxLayoutWidth = 550
        let stack = NSStackView(views: [heading, intro, version, name, row, progress, status, bottom])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 24), stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -24), stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 24), progress.widthAnchor.constraint(equalTo: stack.widthAnchor), status.widthAnchor.constraint(equalTo: stack.widthAnchor)])
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    private var selectedVersion: String { version.titleOfSelectedItem ?? "2.2.4" }
    private func config(_ v: String) throws -> VersionProfile { try ConfigLoader.paths(root: library.sources, version: v).profile }
    @objc private func refresh() {
        guard !busy else { return }
        let paths = try? ConfigLoader.paths(root: library.sources, version: selectedVersion)
        let ready = paths.map { fileExists($0.devDisk) } ?? false
        let hasDownload = paths?.profile.ova_url != nil
        downloadButton.isEnabled = !busy && hasDownload
        if ready {
            status.stringValue = "Compatibility template ready. Create an independent device."
        } else if hasDownload {
            status.stringValue = "Import an archive you are entitled to use, or download the listed community archive for webOS \(selectedVersion).\n1.4.5 also requires the 2.2.4 SDK archive for its boot ISO."
        } else {
            status.stringValue = "Import an archive you are entitled to use for webOS \(selectedVersion). This profile has no automated download; the expected SHA-256 is shown in the documentation.\n1.4.5 also requires the 2.2.4 SDK archive for its boot ISO."
        }
        createButton.isEnabled = ready && RuntimeDependencies.missing.isEmpty
    }
    @objc private func showDependencies() {
        let alert = NSAlert(); alert.messageText = "Runtime Dependencies"
        alert.informativeText = RuntimeDependencies.report + "\n\nSupported external tools: QEMU 11.1.x, Python 3.12 or later, e2fsprogs 1.47.x. Sources: qemu.org/download, python.org/downloads, e2fsprogs.sourceforge.net. QEMU includes its own firmware. Choose an existing tools folder or obtain the tools from their official providers. Homebrew users can install qemu, python and e2fsprogs separately. No installation runs here."
        alert.addButton(withTitle: "Choose Tools Folder…"); alert.addButton(withTitle: "Choose Firmware Folder…"); alert.addButton(withTitle: "Done")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn || response == .alertSecondButtonReturn {
            let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
            panel.message = response == .alertFirstButtonReturn ? "Choose the folder containing executable tools." : "Choose QEMU's complete share/qemu directory, including bios-256k.bin and vgabios-stdvga.bin."
            if panel.runModal() == .OK, let url = panel.url { UserDefaults.standard.set(url.path, forKey: response == .alertFirstButtonReturn ? "DependencyDirectory" : "FirmwareDirectory") }
        }
        refresh()
    }
    @objc private func openSource() {
        if selectedVersion == "1.4.5" {
            let alert = NSAlert()
            alert.messageText = "webOS 1.4.5 is import-only"
            alert.informativeText = "This project does not link to or automate a 1.4.5 download. Obtain an archive you are entitled to use, then choose Import SDK Archive. The expected filename and SHA-256 are in docs/IMAGE_ACQUISITION.md and configs/versions.json."
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }
        let address = "https://github.com/webOSArchive/webos-emulator/releases/tag/\(selectedVersion)"
        let alert = NSAlert()
        alert.messageText = "Community archive source"
        alert.informativeText = "This opens the independent webOS Archive project on GitHub. It is not an HP, Palm or LG service and does not grant rights to the vendor software. Verify the SHA-256 before use."
        alert.addButton(withTitle: "Open GitHub"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, let url = URL(string: address) else { return }
        NSWorkspace.shared.open(url)
    }
    private func setBusy(_ value: Bool) {
        busy = value; if value { failed = false }; version.isEnabled = !value; importButton.isEnabled = !value; downloadButton.isEnabled = !value
        createButton.isEnabled = !value; name.isEnabled = !value
        if value { progress.startAnimation(nil) } else { progress.stopAnimation(nil); refresh() }
    }
    private func validateSpace() throws {
        let attrs = try FileManager.default.attributesOfFileSystem(forPath: library.root.path)
        guard (attrs[.systemFreeSize] as? NSNumber)?.int64Value ?? 0 >= 5_000_000_000 else { throw RuntimeError(message: "Free at least 5 GB on the application data volume and try again.") }
        guard RuntimeDependencies.missing.isEmpty else { throw RuntimeError(message: "Missing tools: \(RuntimeDependencies.missing.joined(separator: ", ")). Open Dependencies to configure them.") }
    }
    @objc private func importArchive() {
        do { try validateSpace() } catch { failure(error); return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.message = "Select the original SDK .ova or .zip archive. Its SHA-256 must match the selected OS profile."
        if panel.runModal() == .OK, let url = panel.url { prepareArchive(url, version: selectedVersion) }
    }
    @objc private func downloadArchive() {
        do {
            try validateSpace()
            let cfg = try config(selectedVersion)
            guard let address = cfg.ova_url else {
                throw RuntimeError(message: "webOS \(selectedVersion) has no automated download. Import an archive you obtained yourself.")
            }
            let alert = NSAlert(); alert.messageText = "Download original SDK archive?"
            alert.informativeText = "Source: \(address)\n\nThe archive contains proprietary Palm/HP software. Public availability does not establish redistribution rights. Continue only if you are entitled to use it. The app will verify SHA-256 before extraction."
            alert.addButton(withTitle: "Download"); alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn, let url = URL(string: address) else { return }
            setBusy(true); cancelButton.isEnabled = true; status.stringValue = "Downloading webOS \(selectedVersion)…"
            session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            task = session?.downloadTask(with: url); task?.resume()
        } catch { failure(error) }
    }
    @objc func cancelDownload() { task?.cancel() }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > 1_000_000_000 { downloadTask.cancel(); return }
        DispatchQueue.main.async {
            self.progress.isIndeterminate = totalBytesExpectedToWrite <= 0
            if totalBytesExpectedToWrite > 0 { self.progress.doubleValue = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100 }
            self.status.stringValue = "Downloading \(ByteCountFormatter.string(fromByteCount: totalBytesWritten, countStyle: .file)) / \(totalBytesExpectedToWrite > 0 ? ByteCountFormatter.string(fromByteCount: totalBytesExpectedToWrite, countStyle: .file) : "unknown size")"
        }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let response = downloadTask.response as? HTTPURLResponse, (200...299).contains(response.statusCode) else { throw RuntimeError(message: "The archive server returned an unsuccessful HTTP response.") }
            let temporary = library.root.appendingPathComponent("download-\(UUID().uuidString).archive")
            try FileManager.default.moveItem(at: location, to: temporary)
            DispatchQueue.main.async { self.prepareArchive(temporary, version: self.selectedVersion, removeTemporary: true) }
        } catch { DispatchQueue.main.async { self.failure(error) } }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        if let error { DispatchQueue.main.async { self.failure(error) } }
    }
    private func prepareArchive(_ archive: URL, version v: String, removeTemporary: Bool = false) {
        setBusy(true); cancelButton.isEnabled = false; status.stringValue = "Verifying SHA-256 and preparing compatibility overlay…"
        DispatchQueue.global(qos: .userInitiated).async {
            defer { if removeTemporary { try? FileManager.default.removeItem(at: archive) } }
            do {
                try self.library.prepareArchive(archive, version: v)
                DispatchQueue.main.async { self.setBusy(false); self.status.stringValue = "Verified archive and compatibility template ready. Enter a name and create your device." }
            } catch { DispatchQueue.main.async { self.failure(error) } }
        }
    }
    @objc private func createDevice() {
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
        setBusy(false); cancelButton.isEnabled = false; failed = true
        status.stringValue = error.localizedDescription + "\nYour existing devices have been preserved. Correct the problem and retry."
    }
}
