// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
// Drives the New Device window headlessly: consent, progress, cancel, failure and delete,
// with a stand-in downloader (no network, no real image). The window is never shown. It
// is drawn into PNG files with cacheDisplay, and the layout is checked in numbers.
//
//   tests/setup_window.sh [OUTPUT_DIR]
import AppKit

private var failures: [String] = []
private func check(_ name: String, _ condition: @autoclosure () -> Bool) {
    if condition() { print("PASS \(name)") } else { print("FAIL \(name)"); failures.append(name) }
}
private func pump(_ seconds: Double = 30, until condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    return condition()
}
private func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
private func button(_ title: String, in root: NSView) -> NSButton? { descendants(root).compactMap { $0 as? NSButton }.first { $0.title == title } }
private func label(containing text: String, in root: NSView) -> NSTextField? {
    descendants(root).compactMap { $0 as? NSTextField }.first { $0.stringValue.contains(text) }
}

private let stub = """
import json, os, signal, sys, time
args = sys.argv[1:]
command = args[0]
root = args[args.index("--root") + 1]
version = args[1] if command in ("plan", "fetch") else ""
settings = json.load(open(os.path.join(root, "stub.json")))
def emit(**event):
    sys.stdout.write(json.dumps(event) + "\\n"); sys.stdout.flush()
if command == "plan":
    print(json.dumps(settings["plan"])); sys.exit(0)
if command == "clear":
    print(json.dumps([])); sys.exit(0)
with open(os.path.join(root, "stub-" + version + ".pid"), "w") as out:
    out.write(str(os.getpid()))
signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
mode = settings.get(version, "half")
emit(event="progress", version=version, bytes=114309888, total=228619776)
if mode == "fail":
    emit(event="error", version=version, code="unavailable", message="The link is not available (HTTP 404). Nothing was installed. Retry later, or use Import to supply a file you are entitled to use.")
    sys.exit(1)
for _ in range(600):
    time.sleep(0.1)
"""

@main
struct SetupWindowTest {
    static func main() throws {
        let args = CommandLine.arguments
        let runtime = URL(fileURLWithPath: args[1]), out = URL(fileURLWithPath: args[2], isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        // Auto Layout reports its problems on standard error.
        let logPath = out.appendingPathComponent("layout.log").path
        let log = open(logPath, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        dup2(log, 2)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let library = DeviceLibrary(root: out.appendingPathComponent("data root"))
        try library.privateDirectory(library.root)
        try library.installRuntime(from: runtime, at: library.sources)
        let sources = library.sources
        let script = out.appendingPathComponent("stub_image_download.py")
        try Data(stub.utf8).write(to: script)
        func configure(_ modes: [String: Any]) throws {
            var settings = modes
            settings["plan"] = [["version": "2.2.4", "host": "github.com", "size": 228_619_776, "url": "", "sha256": "", "path": "", "have": 0],
                                ["version": "1.4.5", "host": "app.box.com", "size": 164_460_248, "url": "", "sha256": "", "path": "", "have": 0]]
            try JSONSerialization.data(withJSONObject: settings).write(to: sources.appendingPathComponent("stub.json"))
        }
        try configure([:])
        let downloader = ImageDownloader(sources: sources, script: script)
        let controller = SetupController(library: library, downloader: downloader)
        guard let window = controller.window, let content = window.contentView else { fatalError("no window") }
        window.appearance = NSAppearance(named: .aqua)  // the same drawing whatever the Mac's setting

        var alerts: [NSAlert] = []
        var answer: NSApplication.ModalResponse = .alertSecondButtonReturn
        var failureAnswer: NSApplication.ModalResponse = .alertThirdButtonReturn
        controller.runAlert = { alert in
            alerts.append(alert)
            return alert.messageText == "The download did not finish" ? failureAnswer : answer
        }

        // MARK: layout

        func layoutProblems(_ state: String) -> [String] {
            content.layoutSubtreeIfNeeded()
            var problems: [String] = []
            let bounds = content.bounds.insetBy(dx: -0.5, dy: -0.5)
            for view in descendants(content) where !view.isHidden {
                let frame = view.convert(view.bounds, to: content)
                if !bounds.contains(frame) { problems.append("\(state): \(type(of: view)) \(frame) is outside the window \(content.bounds)") }
                if let control = view as? NSButton, control.fittingSize.width > control.frame.width + 0.5 {
                    problems.append("\(state): button '\(control.title)' needs \(control.fittingSize.width) but has \(control.frame.width)")
                }
                if let text = view as? NSTextField, !text.isEditable, text.intrinsicContentSize.height > text.frame.height + 1 {
                    problems.append("\(state): text '\(text.stringValue.prefix(30))…' needs \(text.intrinsicContentSize.height) high but has \(text.frame.height)")
                }
                if let stack = view as? NSStackView, stack.orientation == .horizontal, stack.fittingSize.width > stack.frame.width + 0.5 {
                    problems.append("\(state): a row needs \(stack.fittingSize.width) wide but has \(stack.frame.width)")
                }
            }
            return problems
        }
        func scaleText(_ factor: CGFloat) {
            for view in descendants(content) {
                if let control = view as? NSControl, let font = control.font {
                    control.font = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * factor)
                    control.invalidateIntrinsicContentSize()
                }
            }
            content.needsLayout = true
        }
        func render(_ name: String) throws {
            content.layoutSubtreeIfNeeded()
            // The whole window frame, so that the window's own background and title are drawn too.
            let frame = content.superview ?? content
            guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { fatalError("no bitmap") }
            frame.cacheDisplay(in: frame.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
        }
        /// Checks the layout at the usual text size and at 1.3 times it, then restores the text.
        func look(_ state: String) throws {
            try render(state)
            let usual = layoutProblems(state)
            check("\(state): nothing clipped or outside the window at the usual text size \(usual.first ?? "")", usual.isEmpty)
            scaleText(1.3)
            try render(state + "-large-text")
            let large = layoutProblems(state + " (larger text)")
            check("\(state): nothing clipped or outside the window with larger text \(large.first ?? "")", large.isEmpty)
            scaleText(1 / 1.3)
            content.layoutSubtreeIfNeeded()
        }

        func choose(_ title: String) {
            guard let popup = descendants(content).compactMap({ $0 as? NSPopUpButton }).first else { fatalError("no version list") }
            popup.selectItem(withTitle: title)
            _ = popup.target?.perform(popup.action, with: popup)
        }
        func busy() -> Bool { controller.busy }
        func click(_ title: String) {
            guard let target = button(title, in: content) else { fatalError("no button \(title)") }
            check("the button '\(title)' is there and enabled", target.isEnabled)
            target.performClick(nil)
        }
        func alive(_ version: String) -> Bool {
            guard let text = try? String(contentsOf: sources.appendingPathComponent("stub-\(version).pid")), let pid = pid_t(text) else { return false }
            return kill(pid, 0) == 0
        }

        // MARK: the states

        choose("1.4.5")
        try look("1-start")
        check("start: Delete Downloaded Files… is in the window and enabled", button("Delete Downloaded Files…", in: content)?.isEnabled == true)
        check("start: the intro no longer says import-only", label(containing: "import-only", in: content) == nil && label(containing: "Download Images", in: content) != nil)
        check("start: 1.4.5 says it needs 2.2.4 too", label(containing: "also needs the 2.2.4 image", in: content) != nil)

        // Consent, declined.
        answer = .alertSecondButtonReturn
        click("Download Images…")
        check("consent: the alert appears", pump { !alerts.isEmpty })
        let consent = alerts.first
        check("consent: title, one line per image, the sentences and the two buttons",
              consent?.messageText == "Download webOS images?"
              && consent?.informativeText.hasPrefix("webOS 2.2.4: 229 MB from github.com\nwebOS 1.4.5: 164 MB from app.box.com\n") == true
              && consent?.informativeText.contains("Downloading them gives you no rights to them.") == true
              && consent?.informativeText.hasSuffix("Each file is checked against its expected SHA-256 before use.") == true
              && consent?.buttons.map(\.title) == ["Download", "Cancel"])
        check("consent declined: nothing was started", pump { !busy() } && label(containing: "Nothing was downloaded.", in: content) != nil && !alive("2.2.4"))
        try look("2-declined")

        // Progress, then cancel.
        alerts = []; answer = .alertFirstButtonReturn
        click("Download Images…")
        check("progress: the first image reports its size", pump { label(containing: "Image 1 of 2, webOS 2.2.4: 114 MB of 229 MB", in: content) != nil })
        let bar = descendants(content).compactMap { $0 as? NSProgressIndicator }.first
        check("progress: the bar is determinate and half full", bar?.isIndeterminate == false && abs((bar?.doubleValue ?? 0) - 50) < 0.1)
        check("progress: busy, Cancel Download enabled, the others off, quitting would ask",
              busy() && controller.downloading && button("Cancel Download", in: content)?.isEnabled == true
              && button("Import SDK Archive…", in: content)?.isEnabled == false && button("Delete Downloaded Files…", in: content)?.isEnabled == false)
        try look("3-progress")
        let childAlive = alive("2.2.4")
        click("Cancel Download")
        check("cancel: the window returns to idle", pump { !busy() })
        check("cancel: the child process is gone and the message says progress is kept",
              childAlive && pump(10) { !alive("2.2.4") } && label(containing: "Download cancelled. What was received is kept", in: content) != nil
              && button("Download Images…", in: content)?.isEnabled == true && !controller.failed)
        try look("4-cancelled")

        // Failure.
        try configure(["2.2.4": "fail"])
        alerts = []; answer = .alertFirstButtonReturn; failureAnswer = .alertThirdButtonReturn
        click("Download Images…")
        check("failure: the alert appears after the consent", pump { alerts.count >= 2 })
        let failure = alerts.count >= 2 ? alerts[1] : nil
        check("failure: the downloader's own message, the import alternative and the three buttons",
              failure?.messageText == "The download did not finish"
              && failure?.informativeText.hasPrefix("The link is not available (HTTP 404).") == true
              && failure?.informativeText.contains("Import SDK Archive…") == true
              && failure?.buttons.map(\.title) == ["Retry", "Import SDK Archive…", "Close"])
        check("failure: the window keeps the message, offers Copy Details and Import, and is idle",
              pump { !busy() } && controller.failed && button("Copy Details", in: content)?.isHidden == false
              && button("Import SDK Archive…", in: content)?.isEnabled == true && label(containing: "Your existing devices have been preserved.", in: content) != nil
              && !alive("2.2.4"))
        try look("5-failed")

        // Delete.
        alerts = []; answer = .alertSecondButtonReturn
        click("Delete Downloaded Files…")
        check("delete: it asks first, with the fixed sentence, and Cancel keeps everything",
              alerts.first?.messageText == "Delete downloaded webOS files? Your devices are not affected."
              && alerts.first?.buttons.map(\.title) == ["Delete", "Cancel"] && !busy())
        answer = .alertFirstButtonReturn
        click("Delete Downloaded Files…")
        check("delete: confirmed, it reports and returns to idle", pump { label(containing: "no downloaded files to delete", in: content) != nil } && !busy())
        try look("6-deleted")

        // A damaged app says why in the window, instead of leaving a bare disabled button.
        controller.dependencyProblem = { "Reinstall the app: bin/qemu-img is missing from it." }
        choose("2.2.4")
        check("damaged app: the window names the missing file and says to reinstall",
              label(containing: "Reinstall the app: bin/qemu-img is missing from it.", in: content) != nil
              && button("Create Device", in: content)?.isEnabled == false)
        try look("7-damaged")
        controller.dependencyProblem = { nil }
        choose("2.2.4")
        check("damaged app: with the tools whole again the reason is gone", label(containing: "Reinstall the app", in: content) == nil)

        // The tools window: which tools are in use, and the way back to the built-in ones.
        let builtIn = SetupController.dependenciesAlert(report: "qemu-img: /A/Tools/bin/qemu-img", inUse: RuntimeDependencies.inUse(selected: nil, firmware: nil, bundled: true),
                                                        bundled: true, hasChosenFolder: false)
        check("tools window: built-in tools are named and there is nothing to go back from",
              builtIn.informativeText.hasPrefix("Tools in use: the ones built into this app.\nFirmware in use: the one built into this app.")
              && builtIn.buttons.map(\.title) == ["Choose Tools Folder…", "Choose Firmware Folder…", "Done"])
        let chosen = SetupController.dependenciesAlert(report: "qemu-img: /Volumes/Old Tools/qemu-img",
                                                       inUse: RuntimeDependencies.inUse(selected: "/Volumes/Old Tools", firmware: "/Volumes/Old Firmware", bundled: true),
                                                       bundled: true, hasChosenFolder: true)
        check("tools window: a folder chosen in 0.1.0 is named as in use, and Use Built-in Tools is offered",
              chosen.informativeText.contains("the folder you chose, /Volumes/Old Tools, instead of the ones built into this app")
              && chosen.informativeText.contains("the folder you chose, /Volumes/Old Firmware, instead of the one built into this app")
              && chosen.buttons.map(\.title) == ["Choose Tools Folder…", "Choose Firmware Folder…", "Use Built-in Tools", "Done"])
        let developer = SetupController.dependenciesAlert(report: "", inUse: RuntimeDependencies.inUse(selected: "/x", firmware: nil, bundled: false), bundled: false, hasChosenFolder: true)
        check("tools window: an app without built-in tools offers to forget the chosen folders",
              developer.buttons.map(\.title).contains("Forget Chosen Folders") && !developer.buttons.map(\.title).contains("Use Built-in Tools"))

        // The other alerts, from their definitions.
        let sample = SetupController.failureAlert(DownloadFailure(version: "2.2.4", code: "space", message: "The disk is full."))
        check("failure alert: Retry is the default button", sample.buttons.first?.title == "Retry")

        let layout = (try? String(contentsOfFile: logPath)) ?? ""
        check("no Auto Layout warnings were logged", !layout.contains("Unable to simultaneously satisfy") && !layout.contains("NSLayoutConstraint"))
        ImageDownloader.stopAll()
        check("no download process is left", !alive("2.2.4") && !alive("1.4.5"))
        try? fm.removeItem(at: library.root)
        print(failures.isEmpty ? "Setup window checks passed (headless; images in \(out.path))" : "\(failures.count) setup window checks FAILED")
        exit(failures.isEmpty ? 0 : 1)
    }
}
