// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
// Drives the welcome window and the main window's tour headlessly, with a stand-in
// downloader (no network, no real image) and a made-up library in a temporary data root.
// No machine is started. Nothing is put on the screen: windows are drawn into PNG files
// with cacheDisplay (not a screen capture) and the layout is checked in numbers, at both
// appearances, at the usual text size and at 1.3 times it, and at the smallest main window.
//
//   tests/welcome_window.sh [OUTPUT_DIR]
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
private func button(_ title: String, in root: NSView) -> NSButton? {
    descendants(root).compactMap { $0 as? NSButton }.first { $0.title == title && !$0.isHidden }
}
private func label(containing text: String, in root: NSView) -> NSTextField? {
    descendants(root).compactMap { $0 as? NSTextField }.first { $0.stringValue.contains(text) && !$0.isHidden }
}
private func key(_ code: UInt16, _ chars: String, in window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                     context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
}

/// Stands in for the network: answers every request from `reply`, counts them and remembers the last,
/// and never leaves the process.
final class UpdateStub: URLProtocol {
    static var requests = 0
    static var last: URLRequest?
    static var status = 200
    static var body = Data("[]".utf8)
    static var failure: URLError.Code?
    static var delay = 0.0
    static func reset() { requests = 0; last = nil; status = 200; body = Data("[]".utf8); failure = nil; delay = 0 }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests += 1; Self.last = request
        let work = { [self] in
            if let code = Self.failure { client?.urlProtocol(self, didFailWithError: URLError(code)); return }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1",
                                                                headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Self.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        if Self.delay > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + Self.delay, execute: work) } else { work() }
    }
    override func stopLoading() {}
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
mode = settings.get(version, "done")
emit(event="progress", version=version, bytes=114309888, total=228619776)
if mode == "fail":
    emit(event="error", version=version, code="unavailable", message="The link is not available (HTTP 404). Nothing was installed. Retry later, or use Import to supply a file you are entitled to use.")
    sys.exit(1)
if mode == "done":
    emit(event="done", version=version, path=os.path.join(root, "images", "original", version + ".bin"))
    sys.exit(0)
for _ in range(600):
    time.sleep(0.1)
"""

/// The menu item a line of the map's shortcut list names, or nil if the menu has none like it.
private func menuItem(for line: String, in menu: NSMenu) -> NSMenuItem? {
    let symbols: [(Character, NSEvent.ModifierFlags)] = [("\u{2318}", .command), ("\u{2325}", .option), ("\u{2303}", .control)]
    var rest = Substring(line), mask: NSEvent.ModifierFlags = []
    while let first = rest.first, let found = symbols.first(where: { $0.0 == first }) { mask.insert(found.1); rest = rest.dropFirst() }
    let parts = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
    guard parts.count == 2 else { return nil }
    let wanted = parts[0] == "\u{21A9}" ? "\r" : String(parts[0]).lowercased()
    let name = parts[1].trimmingCharacters(in: .whitespaces)
    func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
    return items(menu).first { item in
        item.title.hasPrefix(name) && item.keyEquivalent.lowercased() == wanted
            && item.keyEquivalentModifierMask.intersection([.command, .option, .control]) == mask
    }
}

@main
struct WelcomeWindowTest {
    static func main() throws {
        let args = CommandLine.arguments
        let out = URL(fileURLWithPath: args[1], isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let logPath = out.appendingPathComponent("layout.log").path
        let log = open(logPath, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        dup2(log, 2)  // Auto Layout reports its problems on standard error
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Presentation.headless = true
        let suiteName = "webos-welcome-window-test-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        defer {
            suite.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
        }
        UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)

        // A made-up library in an empty temporary data root.
        let dataRoot = out.appendingPathComponent("data root", isDirectory: true)
        try? fm.removeItem(at: dataRoot)
        let library = DeviceLibrary(root: dataRoot)
        try library.initialize()
        let sources = library.sources
        let script = out.appendingPathComponent("stub_image_download.py")
        try Data(stub.utf8).write(to: script)
        func configure(_ modes: [String: Any]) throws {
            var settings = modes
            settings["plan"] = [["version": "2.2.4", "host": "github.com", "size": 228_619_776, "url": "", "sha256": "", "path": "", "have": 0],
                                ["version": "1.4.5", "host": "app.box.com", "size": 164_460_248, "url": "", "sha256": "", "path": "", "have": 0]]
            try JSONSerialization.data(withJSONObject: settings).write(to: sources.appendingPathComponent("stub.json"))
        }
        func plan(_ versions: [String]) throws {
            let all: [String: [String: Any]] = ["2.2.4": ["version": "2.2.4", "host": "github.com", "size": 228_619_776, "url": "", "sha256": "", "path": "", "have": 0],
                                               "1.4.5": ["version": "1.4.5", "host": "app.box.com", "size": 164_460_248, "url": "", "sha256": "", "path": "", "have": 0]]
            let current = (try? JSONSerialization.jsonObject(with: Data(contentsOf: sources.appendingPathComponent("stub.json"))) as? [String: Any]) ?? [:]
            var settings = current
            settings["plan"] = versions.compactMap { all[$0] }
            try JSONSerialization.data(withJSONObject: settings).write(to: sources.appendingPathComponent("stub.json"))
        }
        /// What a verified archive leaves behind, made up: templates, the boot image and the display ROM.
        func seedTemplates(_ version: String) throws {
            let shared = try ConfigLoader.paths(root: sources, version: version)
            for file in [shared.devDisk, shared.base, shared.bootISO, shared.vgaROM] { try? fm.removeItem(at: file) }
            try library.privateDirectory(shared.bootISO.deletingLastPathComponent())
            try Data("fixture ISO; not bootable".utf8).write(to: shared.bootISO)
            try library.privateDirectory(shared.vgaROM.deletingLastPathComponent())
            try Data(repeating: 0, count: 512).write(to: shared.vgaROM)
            try library.command("qemu-img", ["create", "-f", "qcow2", shared.base.path, "8M"])
            try library.command("qemu-img", ["create", "-f", "qcow2", shared.devDisk.path, "8M"])
        }
        func alive(_ version: String) -> Bool {
            guard let text = try? String(contentsOf: sources.appendingPathComponent("stub-\(version).pid")), let pid = pid_t(text) else { return false }
            return kill(pid, 0) == 0
        }
        var started = 0
        func deviceCount() -> Int { (try? library.records().count) ?? -1 }
        func newMain(devices: Bool = false) throws -> MainWindowController {
            let main = MainWindowController(root: dataRoot, library: library, downloader: ImageDownloader(sources: sources, script: script),
                                            defaults: suite, autoLaunch: false)
            main.startAfterGuide = { started += 1 }
            return main
        }
        func resetPreferences() {
            for key in [Welcome.seenKey, Welcome.tourOfferedKey, Welcome.checkForUpdatesKey] { suite.removeObject(forKey: key) }
            UserDefaults.standard.removeObject(forKey: "SelectedDevice")
            UserDefaults.standard.removeObject(forKey: "LastVersion")
        }

        // MARK: layout helpers

        func layoutProblems(_ root: NSView, _ state: String, scope: [NSView]? = nil) -> [String] {
            root.layoutSubtreeIfNeeded()
            var problems: [String] = []
            let bounds = root.bounds.insetBy(dx: -0.5, dy: -0.5)
            for view in (scope.map { $0.flatMap { [$0] + descendants($0) } } ?? descendants(root)) where !view.isHiddenOrHasHiddenAncestor && !(view is TourCard) {
                let frame = view.convert(view.bounds, to: root)
                if frame.width < 0.5 || frame.height < 0.5 { continue }
                if !bounds.contains(frame) { problems.append("\(state): \(type(of: view)) '\((view as? NSButton)?.title ?? "")' in \(view.superview.map { "\(type(of: $0))" } ?? "") \(frame) is outside the window \(root.bounds)") }
                if let control = view as? NSButton, !(control.cell is NSPopUpButtonCell), control.fittingSize.width > control.frame.width + 0.5 {
                    problems.append("\(state): button '\(control.title)' (\(control.superview.map { "\(type(of: $0))" } ?? "")) needs \(control.fittingSize.width) but has \(control.frame.width)")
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
        func scaleText(_ root: NSView, _ factor: CGFloat) {
            for view in descendants(root) {
                if let control = view as? NSControl, let font = control.font {
                    control.font = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * factor)
                    control.invalidateIntrinsicContentSize()
                }
            }
            root.needsLayout = true
        }
        func brightness(_ png: Data) -> Double {
            guard let rep = NSBitmapImageRep(data: png) else { return -1 }
            var total = 0.0, count = 0.0
            for y in stride(from: 0, to: rep.pixelsHigh, by: 7) { for x in stride(from: 0, to: rep.pixelsWide, by: 7) {
                if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) { total += Double(c.redComponent + c.greenComponent + c.blueComponent) / 3; count += 1 }
            } }
            return count > 0 ? total / count : -1
        }
        var rendered: [String: Double] = [:]
        func render(_ window: NSWindow, _ name: String) throws {
            guard let content = window.contentView else { return }
            content.layoutSubtreeIfNeeded()
            let frame = content.superview ?? content
            guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { fatalError("no bitmap") }
            frame.cacheDisplay(in: frame.bounds, to: rep)
            let png = rep.representation(using: .png, properties: [:])!
            try png.write(to: out.appendingPathComponent(name + ".png"))
            rendered[name] = brightness(png)
        }
        /// Draws and checks one state at both appearances and both text sizes.
        /// `scope` limits the layout check to the parts of a window this task added.
        func look(_ window: NSWindow, _ state: String, fit: (() -> Void)? = nil, scope: (() -> [NSView])? = nil, extra: ((NSView, String) -> [String])? = nil) throws {
            guard let content = window.contentView else { return }
            for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
                window.appearance = NSAppearance(named: appearance)
                try render(window, "\(state)-\(suffix)")
                let usual = layoutProblems(content, state, scope: scope?()) + (extra?(content, state) ?? [])
                check("\(state), \(suffix): nothing clipped or outside the window at the usual text size \(usual.first ?? "")", usual.isEmpty)
            }
            window.appearance = NSAppearance(named: .aqua)
            scaleText(content, 1.3); fit?()
            try render(window, "\(state)-large-text")
            let large = layoutProblems(content, state + " (larger text)", scope: scope?()) + (extra?(content, state + " (larger text)") ?? [])
            check("\(state): nothing clipped or outside the window with text 1.3 times as large \(large.first ?? "")", large.isEmpty)
            scaleText(content, 1 / 1.3); fit?()
            content.layoutSubtreeIfNeeded()
        }

        // MARK: 1. the start page

        resetPreferences()
        let main = try newMain()
        check("a window with no device and nothing seen decides on the welcome",
              Welcome.decide(deviceCount: 0, welcomeSeen: false, tourOffered: false) == .welcome)
        main.presentLaunch()
        guard let welcome = main.welcome, let window = welcome.window, let content = window.contentView else { fatalError("the welcome was not made") }
        welcome.setup.dependencyProblem = { nil }
        var alerts: [NSAlert] = []
        var answer: NSApplication.ModalResponse = .alertSecondButtonReturn
        var failureAnswer: NSApplication.ModalResponse = .alertThirdButtonReturn
        welcome.setup.runAlert = { alert in
            alerts.append(alert)
            if alert.messageText == "That did not work" { return .alertFirstButtonReturn }  // OK: copies nothing
            return alert.messageText == "The download did not finish" ? failureAnswer : answer
        }
        welcome.setup.prepareImage = { version, _ in try seedTemplates(version) }
        try configure([:])

        check("the launch showed the welcome and not the New Device window", welcome.page == .start && main.welcome != nil)
        check("title is Welcome to webOS on macOS", window.title == "Welcome to webOS on macOS" && welcome.pageTitle == "Welcome to webOS on macOS")
        check("the two paths have the fixed words",
              button("Guide me", in: content) != nil && button("I know my way around: show me where things are", in: content) != nil)
        check("the update checkbox has the fixed words and is on when nothing was stored",
              welcome.updatesCheck.title == "Check for updates when the app opens" && welcome.updatesCheck.state == .on
              && !welcome.updatesCheck.isHidden && suite.object(forKey: Welcome.checkForUpdatesKey) == nil)
        welcome.updatesCheck.performClick(nil)
        check("turning the checkbox off stores CheckForUpdates false and nothing else", suite.object(forKey: Welcome.checkForUpdatesKey) as? Bool == false)
        welcome.updatesCheck.performClick(nil)
        check("turning it on again stores true", suite.object(forKey: Welcome.checkForUpdatesKey) as? Bool == true)
        check("only the two paths and Skip are offered on the first screen",
              welcome.pageButtons.map(\.title) == ["Guide me", "I know my way around: show me where things are", "Skip"])
        check("Guide me is the default button and Skip answers Esc",
              window.defaultButtonCell?.title == "Guide me" && button("Skip", in: content)?.keyEquivalent == "\u{1b}")
        check("keyboard focus starts on Guide me", window.firstResponder === button("Guide me", in: content))
        check("every control of the first screen can take keyboard focus and has a spoken name",
              welcome.pageButtons.allSatisfy { !$0.refusesFirstResponder && $0.isEnabled && !($0.accessibilityLabel() ?? "").isEmpty }
              && welcome.updatesCheck.acceptsFirstResponder && !(welcome.updatesCheck.accessibilityLabel() ?? "").isEmpty
              && button("Guide me", in: content)?.accessibilityHelp()?.isEmpty == false)
        try look(window, "01-start", fit: { welcome.fitToContent() })

        // MARK: 2. the guided path, by keyboard

        check("Return on the first screen takes the guided path", window.performKeyEquivalent(with: key(36, "\r", in: window)) && welcome.page == .version)
        check("the version page: title, 2.2.4 chosen and called recommended",
              welcome.pageTitle == "Choose a webOS version"
              && descendants(content).compactMap { $0 as? NSPopUpButton }.first?.titleOfSelectedItem == "webOS 2.2.4 (recommended)"
              && label(containing: "like the HP Pre 3", in: content) != nil)
        let versions = descendants(content).compactMap { $0 as? NSPopUpButton }.first
        check("all three versions are offered", versions?.itemTitles == ["webOS 1.4.5", "webOS 2.2.4 (recommended)", "webOS 3.0.5"])
        versions?.selectItem(withTitle: "webOS 1.4.5"); _ = versions?.target?.perform(versions?.action, with: versions)
        check("choosing 1.4.5 says it fetches the 2.2.4 files too", label(containing: "also needs the webOS 2.2.4 files", in: content) != nil)
        try look(window, "02-version", fit: { welcome.fitToContent() })
        versions?.selectItem(withTitle: "webOS 2.2.4 (recommended)"); _ = versions?.target?.perform(versions?.action, with: versions)
        button("Back", in: content)?.performClick(nil)
        check("Back returns to the first screen", welcome.page == .start)
        check("Return again goes on, and Return on the version page goes to the files",
              window.performKeyEquivalent(with: key(36, "\r", in: window)) && window.performKeyEquivalent(with: key(36, "\r", in: window)) && welcome.page == .files)
        check("the files page shows the download and import buttons and hides the maintenance ones",
              welcome.pageTitle == "Get the webOS files" && button("Download Images…", in: content)?.isEnabled == true
              && button("Import SDK Archive…", in: content)?.isEnabled == true && button("Skip", in: content) != nil
              && button("Image Sources…", in: content) == nil && button("Delete Downloaded Files…", in: content) == nil
              && label(containing: "Create a virtual webOS device", in: content) == nil)
        check("the files page says nothing is downloaded until the person agrees", label(containing: "Nothing is downloaded until you agree", in: content) != nil)
        try look(window, "03-files", fit: { welcome.fitToContent() })

        // A damaged app says why, in the window, instead of showing a bare disabled button.
        try seedTemplates("2.2.4")
        welcome.setup.select(version: "2.2.4")
        welcome.setup.dependencyProblem = { "Reinstall the app: bin/qemu-img is missing from it." }
        welcome.setup.select(version: "2.2.4")
        welcome.fitToContent()
        check("a damaged bundled tool is named in the window, with the instruction to reinstall",
              label(containing: "Reinstall the app: bin/qemu-img is missing from it.", in: content) != nil
              && button("Create Device", in: content)?.isEnabled == false)
        try look(window, "04-damaged", fit: { welcome.fitToContent() })
        welcome.setup.dependencyProblem = { nil }
        welcome.setup.select(version: "2.2.4")
        check("with the tools whole the reason is gone and Create Device is on",
              label(containing: "Reinstall the app", in: content) == nil && button("Create Device", in: content)?.isEnabled == true)
        for version in ["2.2.4"] {
            let paths = try ConfigLoader.paths(root: sources, version: version)
            for file in [paths.devDisk, paths.base, paths.bootISO, paths.vgaROM] { try? fm.removeItem(at: file) }
        }
        welcome.setup.select(version: "2.2.4")

        // MARK: 3. choosing 1.4.5 fetches both images, under one consent; declining downloads nothing

        welcome.setup.select(version: "1.4.5")
        alerts = []; answer = .alertSecondButtonReturn
        button("Download Images…", in: content)?.performClick(nil)
        check("consent for 1.4.5 lists both images", pump { !alerts.isEmpty }
              && alerts.first?.informativeText.contains("webOS 2.2.4: 229 MB from github.com") == true
              && alerts.first?.informativeText.contains("webOS 1.4.5: 164 MB from app.box.com") == true)
        check("declining the consent starts nothing and keeps the welcome", pump { !welcome.busy } && !alive("2.2.4") && !alive("1.4.5")
              && deviceCount() == 0)
        welcome.setup.select(version: "2.2.4")
        try plan(["2.2.4"])

        // MARK: 4. cancel in the middle, then quitting

        try configure(["2.2.4": "half"]); try plan(["2.2.4"])
        alerts = []; answer = .alertFirstButtonReturn
        button("Download Images…", in: content)?.performClick(nil)
        check("a download that began in the welcome is a pending operation for quitting",
              pump { welcome.downloading } && main.pendingOperation != nil && main.downloading)
        check("the close button does not close the welcome while it runs", window.delegate?.windowShouldClose?(window) == false && suite.object(forKey: Welcome.seenKey) == nil)
        check("while it runs Skip, Back and the close button are plainly off, and a line says to cancel first",
              !welcome.skipEnabled && !welcome.backEnabled && !welcome.closeButtonEnabled
              && welcome.busyNoteText?.contains("press Cancel Download first") == true
              && button("Skip", in: content)?.accessibilityHelp()?.contains("Cancel Download") == true)
        check("and pressing them anyway changes nothing", { welcome.skip(); return welcome.page == .files && suite.object(forKey: Welcome.seenKey) == nil }())
        try look(window, "05-progress", fit: { welcome.fitToContent() })
        let childRunning = alive("2.2.4")
        main.cancelDownload()
        check("cancelling stops the child and the welcome is idle again", pump { !welcome.busy } && childRunning && pump(10) { !alive("2.2.4") })
        check("then Skip, Back and the close button work again and the line is gone",
              welcome.skipEnabled && welcome.backEnabled && welcome.closeButtonEnabled && welcome.busyNoteText == nil)
        check("after the cancel no device exists and the next launch shows the welcome again",
              deviceCount() == 0 && suite.object(forKey: Welcome.seenKey) == nil
              && Welcome.decide(deviceCount: deviceCount(), welcomeSeen: suite.bool(forKey: Welcome.seenKey), tourOffered: false) == .welcome)

        // MARK: 5. a failed download: Copy Details, no device, the welcome is still to come

        try configure(["2.2.4": "fail"]); try plan(["2.2.4"])
        alerts = []; answer = .alertFirstButtonReturn; failureAnswer = .alertThirdButtonReturn
        button("Download Images…", in: content)?.performClick(nil)
        check("the failure says what happened and offers Retry, Import and Close",
              pump { alerts.count >= 2 } && alerts[1].informativeText.hasPrefix("The link is not available (HTTP 404).")
              && alerts[1].buttons.map(\.title) == ["Retry", "Import SDK Archive…", "Close"])
        check("the window keeps Copy Details; nothing was made; the welcome is not marked seen",
              pump { !welcome.busy } && button("Copy Details", in: content) != nil && deviceCount() == 0
              && suite.object(forKey: Welcome.seenKey) == nil && !alive("2.2.4")
              && Welcome.decide(deviceCount: deviceCount(), welcomeSeen: false, tourOffered: false) == .welcome)
        NSPasteboard.general.clearContents()
        button("Copy Details", in: content)?.performClick(nil)
        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        check("Copy Details puts the message and the app version on the clipboard",
              copied.contains("The link is not available (HTTP 404)") && copied.contains(ErrorAlert.appVersion))
        try look(window, "06-failed", fit: { welcome.fitToContent() })

        // MARK: 5b. the download works but the image cannot be prepared: told in an alert, not only in the status line

        struct Unpreparable: LocalizedError { var errorDescription: String? { "The image could not be prepared (test)." } }
        let preparing = welcome.setup.prepareImage
        welcome.setup.prepareImage = { _, _ in throw Unpreparable() }
        try configure([:]); try plan(["2.2.4"])
        alerts = []; answer = .alertFirstButtonReturn
        button("Download Images…", in: content)?.performClick(nil)
        check("a failure after the download is shown in one alert that says what happened, as well as in the window",
              pump { alerts.contains { $0.messageText == "That did not work" } && !welcome.busy }
              && alerts.filter { $0.messageText == "That did not work" }.count == 1
              && alerts.first { $0.messageText == "That did not work" }?.informativeText.contains("The image could not be prepared (test).") == true
              && alerts.first { $0.messageText == "That did not work" }?.buttons.map(\.title) == ["OK", "Copy Details"]
              && button("Copy Details", in: content) != nil && deviceCount() == 0)
        welcome.setup.prepareImage = preparing

        // MARK: 6. download, prepare, create, start, tour

        try configure([:]); try plan(["2.2.4"])
        alerts = []; answer = .alertFirstButtonReturn
        let before = started
        button("Download Images…", in: content)?.performClick(nil)
        check("the downloaded image is prepared and the device is created", pump(60) { deviceCount() == 1 })
        check("the new device is selected, the main window starts it, and the tour begins at the first stop",
              pump { main.tourIsShowing } && started == before + 1
              && UserDefaults.standard.string(forKey: "SelectedDevice") == (try? library.records().first?.id.uuidString))
        check("the welcome is not marked seen before the tour ends", suite.object(forKey: Welcome.seenKey) == nil)
        guard let mainWindow = main.window, let mainContent = mainWindow.contentView else { fatalError("no main window") }
        mainWindow.setContentSize(NSSize(width: 900, height: 620))
        mainWindow.appearance = NSAppearance(named: .aqua)
        mainContent.layoutSubtreeIfNeeded()
        guard let overlay = descendants(mainContent).compactMap({ $0 as? TourOverlay }).first else { fatalError("no tour") }
        check("the tour is the step-by-step one over the real window, on 'Your device'",
              overlay.visibleLabels.count == 1 && overlay.visibleLabels[0].stop.id == "device" && overlay.frame == overlay.superview?.bounds)
        func tourProblems(_ root: NSView, _ state: String) -> [String] {
            root.layoutSubtreeIfNeeded()
            var problems: [String] = []
            let bounds = root.bounds.insetBy(dx: -0.5, dy: -0.5)
            let cards = overlay.visibleLabels + overlay.extraCards
            for card in cards where !bounds.contains(card.frame) { problems.append("\(state): the card '\(card.stop.title)' leaves the window") }
            for (i, a) in cards.enumerated() { for b in cards[(i + 1)...] where a.frame.intersects(b.frame) { problems.append("\(state): cards '\(a.stop.title)' and '\(b.stop.title)' overlap") } }
            return problems
        }
        try look(mainWindow, "07-tour-step", scope: { [overlay] }, extra: tourProblems)
        // Through every stop, by keyboard.
        var seen: [String] = []
        for _ in 0..<20 where main.tourIsShowing {
            if let id = overlay.visibleLabels.first?.stop.id { seen.append(id) }
            if seen.count == 5 { try look(mainWindow, "08-tour-middle", scope: { [overlay] }, extra: tourProblems) }
            _ = overlay.keyFilter(key(36, "\r", in: mainWindow))
        }
        check("Return steps through every stop and the tour ends after the last one",
              seen == ["device", "newDevice", "startStop", "screen", "gestures", "quickState", "network", "advanced", "help"] && !main.tourIsShowing)
        check("finishing the tour marks the welcome as seen", suite.bool(forKey: Welcome.seenKey))
        check("the next launch shows nothing more", Welcome.decide(deviceCount: 1, welcomeSeen: suite.bool(forKey: Welcome.seenKey), tourOffered: false) == .nothing)
        let guidedDevice = try library.records()[0]

        // MARK: 7. "I know my way around": the map, no device needed

        try? fm.removeItem(at: library.location(guidedDevice.id))   // our own fixture device
        resetPreferences()
        let mapMain = try newMain()
        mapMain.showWelcome()
        guard let mapWelcome = mapMain.welcome, let mapWindow = mapWelcome.window else { fatalError("no welcome") }
        check("the map path starts with no device", deviceCount() == 0)
        button("I know my way around: show me where things are", in: mapWindow.contentView!)?.performClick(nil)
        guard let mapMainContent = mapMain.window?.contentView else { fatalError() }
        mapMain.window?.setContentSize(NSSize(width: 900, height: 620))
        mapMainContent.layoutSubtreeIfNeeded()
        guard let map = descendants(mapMainContent).compactMap({ $0 as? TourOverlay }).first else { fatalError("no map") }
        check("the map labels every control at once and lists the shortcuts, with no device",
              mapMain.tourIsShowing && map.visibleLabels.count == 9 && map.extraCards.count == 1 && started >= 0)
        check("the map is not marked seen until it is closed", suite.object(forKey: Welcome.seenKey) == nil)
        mapMain.window?.appearance = NSAppearance(named: .aqua)
        try look(mapMain.window!, "09-map", scope: { [map] }, extra: { root, state in
            root.layoutSubtreeIfNeeded()
            var problems: [String] = []
            let cards = map.visibleLabels + map.extraCards
            for card in cards where !root.bounds.insetBy(dx: -0.5, dy: -0.5).contains(card.frame) { problems.append("\(state): the card '\(card.stop.title)' leaves the window") }
            for (i, a) in cards.enumerated() { for b in cards[(i + 1)...] where a.frame.intersects(b.frame) { problems.append("\(state): cards '\(a.stop.title)' and '\(b.stop.title)' overlap") } }
            return problems
        })
        // The map on the real window at every size that matters: no label hides a small control or a number.
        mapMain.window?.minSize = NSSize(width: 900, height: 600)
        for size in [NSSize(width: 900, height: 600), NSSize(width: 900, height: 620), NSSize(width: 1180, height: 840)] {
            let tag = "\(Int(size.width))x\(Int(size.height))"
            mapMain.window?.setContentSize(size)
            mapMainContent.layoutSubtreeIfNeeded(); map.layoutSubtreeIfNeeded()
            let cards = map.visibleLabels + map.extraCards
            let badges = map.badges.filter { !$0.isHidden }
            let controls = mapMain.tourTargets().map { map.convert($0.1.bounds, from: $0.1) }
            let areaLimit = 0.12 * map.bounds.width * map.bounds.height
                        check("real map at \(tag): nine numbers, all inside, none on another", badges.count == 9 && badges.allSatisfy { map.bounds.contains($0.frame) }
                  && badges.indices.allSatisfy { i in badges.indices.allSatisfy { j in i >= j || !badges[i].frame.intersects(badges[j].frame) } })
            let order = map.subviews
            let lastCard = cards.compactMap { order.firstIndex(of: $0) }.max() ?? 0
            check("real map at \(tag): numbers are above every label", badges.allSatisfy { (order.firstIndex(of: $0) ?? -1) > lastCard })
            check("real map at \(tag): no label covers a number", !cards.contains { c in badges.contains { c.frame.intersects($0.frame) } })
            let regionCoverers = cards.filter { c in controls.contains { $0.width * $0.height >= areaLimit && c.frame.intersects($0) } }.map { $0.stop.id }
            check("real map at \(tag): no label covers a named control; only the shortcut list may sit on the screen, and only in the smallest windows \(regionCoverers)",
                  !cards.contains { c in controls.contains { $0.width * $0.height < areaLimit && c.frame.intersects($0) } }
                  && (regionCoverers.isEmpty || (regionCoverers == ["shortcuts"] && size.width < 1000)))
            check("real map at \(tag): labels inside the window and apart",
                  cards.allSatisfy { map.bounds.contains($0.frame) }
                  && cards.indices.allSatisfy { i in cards.indices.allSatisfy { j in i >= j || !cards[i].frame.intersects(cards[j].frame) } })
            let onScreen = cards.filter { c in controls.contains { $0.width * $0.height >= areaLimit && c.frame.intersects($0) } }.count
            var unnamed: [NSRect] = []
            func gather(_ v: NSView) { for c in v.subviews where !c.isHidden && c !== map { if c is NSButton || c is NSPopUpButton || (c as? NSTextField)?.isEditable == true { unnamed.append(map.convert(c.bounds, from: c)) }; gather(c) } }
            gather(mapMainContent)
            let covered = cards.filter { c in unnamed.contains { c.frame.intersects($0) } }.count
            print("INFO real map at \(tag): \(covered) of \(cards.count) labels sit on a button or field the tour does not name")
            let coverers = cards.filter { c in unnamed.contains { c.frame.intersects($0) } }.map { $0.stop.id }
            check("real map at \(tag): no label covers a button or field the tour does not name \(coverers)", coverers.isEmpty)
            print("INFO real map at \(tag): \(onScreen) of \(cards.count) labels sit on the screen region")
            try render(mapMain.window!, "09-map-\(Int(size.width))x\(Int(size.height))")
        }
        mapMain.window?.setContentSize(NSSize(width: 900, height: 620))
        mapMainContent.layoutSubtreeIfNeeded()
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0,
                                       windowNumber: mapMain.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        map.mouseDown(with: click)
        check("one click closes the map, and then the welcome counts as seen", !mapMain.tourIsShowing && suite.bool(forKey: Welcome.seenKey))
        // Every control the tour points at is on screen at the smallest window, large enough and not on top of another.
        let targets = mapMain.tourTargets()
        let content9 = mapMain.window!.contentView!
        check("all nine stops have a control to point at", targets.map { $0.0.id } == TourStop.all.map(\.id))
        let rects = targets.map { ($0.0.id, $0.1.convert($0.1.bounds, to: content9)) }
        check("at the smallest window every stop's control is fully inside it",
              rects.allSatisfy { content9.bounds.insetBy(dx: -0.5, dy: -0.5).contains($0.1) && $0.1.width > 8 && $0.1.height > 8 })
        let top = descendants(content9).compactMap { $0 as? NSStackView }.first { $0.arrangedSubviews.contains { ($0 as? NSButton)?.title == "Screenshot" } }
        let row = (top?.arrangedSubviews ?? []).filter { !$0.isHidden }.map { $0.convert($0.bounds, to: content9) }
        check("the top bar's controls, the new Help one included, do not run into each other",
              !row.isEmpty && row.indices.allSatisfy { i in row.indices.allSatisfy { j in i >= j || !row[i].insetBy(dx: 3, dy: 0).intersects(row[j].insetBy(dx: 3, dy: 0)) } })

        // Shortcut list against the real menu.
        let menu = makeMainMenu(for: mapMain)
        let lines = TourOverlay.shortcutText.split(separator: "\n").map(String.init)
        let missing = lines.filter { line in menuItem(for: line, in: menu) == nil }
        check("every shortcut in the map is in the real menu, with the same keys: \(missing)", missing.isEmpty)

        // MARK: 8. Skip and Esc

        resetPreferences()
        let skipMain = try newMain()
        var skipped = 0
        skipMain.showWelcome()
        guard let skipWelcome = skipMain.welcome, let skipWindow = skipWelcome.window else { fatalError() }
        skipWelcome.onSkip = { skipped += 1 }
        check("Esc is Skip: it closes the welcome, marks it seen and tells the app",
              skipWindow.performKeyEquivalent(with: key(53, "\u{1b}", in: skipWindow)) && suite.bool(forKey: Welcome.seenKey) && skipped == 1
              && Welcome.decide(deviceCount: 0, welcomeSeen: true, tourOffered: false) == .nothing)
        resetPreferences()
        skipMain.showWelcome()
        button("Guide me", in: skipWindow.contentView!)?.performClick(nil)
        button("Skip", in: skipWindow.contentView!)?.performClick(nil)
        check("Skip on the second page leaves too", suite.bool(forKey: Welcome.seenKey) && skipped == 2)

        // MARK: 9. a person who has devices: one line, once

        resetPreferences()
        try seedTemplates("2.2.4")
        let existing = try library.create(name: "Kept", version: "2.2.4")
        let existingFile = library.location(existing.id).appendingPathComponent("device.json")
        let existingBytes = try Data(contentsOf: existingFile)
        let listing = (try? fm.subpathsOfDirectory(atPath: library.location(existing.id).path).sorted()) ?? []
        let upgradeMain = try newMain()
        upgradeMain.presentLaunch()
        check("a person with devices gets the one-line notice, not the welcome", upgradeMain.tourOfferIsShowing && upgradeMain.welcome == nil)
        check("the notice has Show me and Not now, and records that it was offered",
              upgradeMain.tourOfferButtons.map(\.title) == ["Show me", "Not now"] && suite.bool(forKey: Welcome.tourOfferedKey))
        check("the notice's buttons take keyboard focus and are named", upgradeMain.tourOfferButtons.allSatisfy { !$0.refusesFirstResponder && !($0.accessibilityLabel() ?? "").isEmpty })
        upgradeMain.window?.setContentSize(NSSize(width: 900, height: 620))
        try look(upgradeMain.window!, "10-offer", scope: { upgradeMain.noticeView })
        do {
            let offerContent = upgradeMain.window!.contentView!
            offerContent.layoutSubtreeIfNeeded()
            let bar = upgradeMain.noticeView[0].frame
            let topStack = descendants(offerContent).compactMap { $0 as? NSStackView }.first { $0.arrangedSubviews.contains { ($0 as? NSButton)?.title == "Screenshot" } }
            let displayView = descendants(offerContent).first { $0 is DisplayView }
            let displayFrame = displayView.map { $0.convert($0.bounds, to: offerContent) }
            check("the notice sits between the top bar and the display, and the top bar keeps its full height",
                  topStack.map { $0.frame.minY >= bar.maxY - 0.5 && $0.frame.height >= $0.fittingSize.height - 0.5 } == true
                  && displayFrame.map { $0.maxY <= bar.minY + 0.5 } == true && bar.height > 20)
        }
        upgradeMain.tourOfferButtons.last?.performClick(nil)
        check("Not now closes the notice", !upgradeMain.tourOfferIsShowing && !upgradeMain.tourIsShowing)
        let again = try newMain()
        again.presentLaunch()
        check("the next launch does not offer it again", !again.tourOfferIsShowing && again.welcome == nil)
        resetPreferences()
        let accept = try newMain()
        accept.presentLaunch()
        accept.tourOfferButtons.first?.performClick(nil)
        check("Show me starts the step-by-step tour and closes the notice", accept.tourIsShowing && !accept.tourOfferIsShowing)
        check("an existing device is untouched by all of this",
              (try? Data(contentsOf: existingFile)) == existingBytes && ((try? fm.subpathsOfDirectory(atPath: library.location(existing.id).path).sorted()) ?? []) == listing
              && ((try? library.records()) ?? []).map(\.id) == [existing.id])

        // MARK: 9b. a device is started while the welcome is open and setup finishes

        resetPreferences()
        try seedTemplates("2.2.4")
        let runMain = try newMain()
        runMain.forceWelcome = true
        runMain.presentLaunch()
        guard let runWelcome = runMain.welcome, let runWindow = runWelcome.window else { fatalError("no welcome") }
        runWelcome.setup.dependencyProblem = { nil }
        button("Guide me", in: runWindow.contentView!)?.performClick(nil)
        button("Next", in: runWindow.contentView!)?.performClick(nil)
        check("the guided files page is up, with the files already here", runWelcome.page == .files && button("Create Device", in: runWindow.contentView!)?.isEnabled == true)
        let runningBefore = started
        runMain.deviceIsRunning = { true }        // the person pressed Start on the existing device meanwhile
        button("Create Device", in: runWindow.contentView!)?.performClick(nil)
        check("while the device is being made, Skip, Back and the close button are off and the line says it cannot be stopped",
              !runWelcome.skipEnabled && !runWelcome.backEnabled && !runWelcome.closeButtonEnabled
              && runWelcome.busyNoteText == "This step cannot be stopped. Please wait for it to finish.")
        check("the second device is made", pump(60) { deviceCount() == 2 && !runWelcome.busy })
        check("the running device stays selected and running: nothing was selected, stopped or started",
              runMain.selectedDeviceID == existing.id && started == runningBefore
              && UserDefaults.standard.string(forKey: "SelectedDevice") == nil && UserDefaults.standard.string(forKey: "LastVersion") == nil)
        check("the tour does not start on the wrong state; it is offered, and the person is told plainly",
              !runMain.tourIsShowing && runMain.tourOfferIsShowing && runMain.tourOfferText.contains("Your new device is ready. Stop the running one"))
        try look(runMain.window!, "11-new-device-ready", scope: { runMain.noticeView })
        for record in (try? library.records()) ?? [] where record.id != existing.id { try? fm.removeItem(at: library.location(record.id)) }
        check("(the second device was ours and is removed again)", deviceCount() == 1)

        // MARK: 9c. no device library: the welcome stays away

        setenv("WEBOS_ROOT", dataRoot.path, 1)
        let bare = MainWindowController(root: dataRoot, library: nil, downloader: nil, defaults: suite, autoLaunch: false)
        unsetenv("WEBOS_ROOT")
        suite.removeObject(forKey: Welcome.seenKey)
        bare.presentLaunch()
        check("with no device library nothing is raised, though nothing was seen", bare.welcome == nil && !bare.tourOfferIsShowing)
        bare.forceWelcome = true
        bare.presentLaunch()
        check("not even when forced: there is nothing to set up", bare.welcome == nil)

        // MARK: 10. Help, then Welcome, and --welcome

        let helpMenu = menu.items.first { $0.submenu?.title == "Help" }?.submenu
        let item = helpMenu?.items.first { $0.title == "Welcome" }
        check("Help has a Welcome item that reopens the welcome",
              item != nil && item?.action == #selector(MainWindowController.showWelcome) && item?.target === mapMain)
        suite.set(true, forKey: Welcome.seenKey)
        let forced = try newMain()
        forced.forceWelcome = true
        forced.presentLaunch()
        check("--welcome shows the welcome although it was seen and a device exists", forced.welcome != nil && forced.welcome?.page == .start)
        let quiet = try newMain()
        quiet.presentLaunch()
        check("without it a seen welcome stays away", quiet.welcome == nil && !quiet.tourOfferIsShowing)

        // MARK: 11. recovery notes come first

        resetPreferences()
        let staged = library.staging.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try library.privateDirectory(staged.appendingPathComponent("images/work"))
        try Data("half a disk".utf8).write(to: staged.appendingPathComponent("images/work/x.qcow2"))
        try fm.removeItem(at: library.location(existing.id))   // none of the fixture devices stays
        let noted = DeviceLibrary(root: dataRoot)
        try noted.initialize()
        let noteMain = MainWindowController(root: dataRoot, library: noted, downloader: ImageDownloader(sources: sources, script: script), defaults: suite)
        check("with notes about interrupted work, the welcome waits for them",
              pump(5) { noteMain.window?.attachedSheet != nil } && noteMain.welcome == nil)
        if let sheet = noteMain.window?.attachedSheet { noteMain.window?.endSheet(sheet) }
        check("then, once they are read, the welcome follows", pump(5) { noteMain.welcome != nil })

        var dropAnswer: NSApplication.ModalResponse = .alertSecondButtonReturn
        // MARK: 12. a calmer window: developer controls live in Advanced

        resetPreferences()
        suite.removeObject(forKey: Welcome.advancedOpenKey)
        UserDefaults.standard.removeObject(forKey: "DeveloperShellEnabled")
        func visible(_ title: String, in root: NSView) -> Bool {
            descendants(root).contains { ($0 as? NSButton)?.title == title && !$0.isHiddenOrHasHiddenAncestor }
        }
        func visibleText(_ text: String, in root: NSView) -> Bool {
            descendants(root).contains { ($0 as? NSTextField)?.stringValue.contains(text) == true && !$0.isHiddenOrHasHiddenAncestor }
        }
        let developerTitles = ["Developer root shell", "SSH port forward (127.0.0.1:5522)", "Developer ports (Luna, debugger, HTTP)", "Save", "Restore", "List", "Run", "Clear"]
        let everydayTitles = ["Start", "Stop", "Restart", "Screenshot", "Fullscreen", "Quick Save", "Quick Resume", "Offline guest network (blocks internet)"]
        func developerControlsShown(_ root: NSView) -> [String] { developerTitles.filter { visible($0, in: root) } }

        let calm = try newMain()
        guard let calmContent = calm.window?.contentView else { fatalError("no main window") }
        calm.window?.setContentSize(NSSize(width: 900, height: 620))
        calm.window?.appearance = NSAppearance(named: .aqua)
        calmContent.layoutSubtreeIfNeeded()
        let advancedHeader = calm.advancedSectionView.header
        check("a first look: the Advanced section is closed and shows only its header, in plain words",
              !calm.advancedSectionView.isOpen && developerControlsShown(calmContent).isEmpty
              && visible("Advanced: developer tools", in: calmContent) && !visibleText("Developer console", in: calmContent)
              && !visibleText("Snapshots", in: calmContent) && !visibleText("Drop an .ipk", in: calmContent))
        check("the everyday controls stay where they were", everydayTitles.allSatisfy { visible($0, in: calmContent) } && visible("New Device…", in: calmContent))
        check("the device information stays", visibleText("Select a device", in: calmContent) || visibleText("QEMU", in: calmContent))
        check("the header is keyboard operable, says collapsed and is named for VoiceOver",
              !advancedHeader.refusesFirstResponder && advancedHeader.isAccessibilityExpanded() == false
              && advancedHeader.accessibilityRole() == .disclosureTriangle && advancedHeader.accessibilityLabel() == "Advanced: developer tools")
        try look(calm.window!, "12-main-closed", scope: { [calm.sidebarView] })

        // Open it: every developer control appears, the choice is stored per user.
        advancedHeader.performClick(nil)
        calmContent.layoutSubtreeIfNeeded()
        check("opening shows the developer shell, port forwards, snapshots, package hint, console and command row",
              calm.advancedSectionView.isOpen && developerTitles.allSatisfy { visible($0, in: calmContent) }
              && visibleText("Snapshots", in: calmContent) && visibleText("Developer console", in: calmContent) && visibleText("Drop an .ipk", in: calmContent)
              && advancedHeader.isAccessibilityExpanded() == true)
        check("the choice is remembered as AdvancedOpen, for the user and not the device", suite.object(forKey: Welcome.advancedOpenKey) as? Bool == true
              && Welcome.advancedOpenKey == "AdvancedOpen")
        try look(calm.window!, "13-main-open", scope: { [calm.sidebarView] })
        let reopened = try newMain()
        check("closing and reopening the app keeps it open, even with the developer shell off", reopened.advancedSectionView.isOpen)
        reopened.advancedSectionView.header.performClick(nil)
        let afterClosing = try newMain()
        check("closing it is remembered too", suite.object(forKey: Welcome.advancedOpenKey) as? Bool == false && !afterClosing.advancedSectionView.isOpen)
        suite.removeObject(forKey: Welcome.advancedOpenKey)
        UserDefaults.standard.set(true, forKey: "DeveloperShellEnabled")
        let shellOn = try newMain()
        check("a person who never chose and already has the developer shell on sees it open", shellOn.advancedSectionView.isOpen
              && shellOn.window?.contentView.map { visible("Run", in: $0) } == true)
        suite.set(false, forKey: Welcome.advancedOpenKey)
        let choseClosed = try newMain()
        check("a person who chose closed keeps it closed although the shell is on", !choseClosed.advancedSectionView.isOpen)
        suite.removeObject(forKey: Welcome.advancedOpenKey)
        UserDefaults.standard.removeObject(forKey: "DeveloperShellEnabled")
        let neverChose = try newMain()
        check("a person who never chose and has the shell off sees it closed", !neverChose.advancedSectionView.isOpen)

        // Menu commands act on state, not on visibility.
        let hiddenMain = try newMain()
        var reported: [String] = []
        hiddenMain.onError = { reported.append($0) }
        let hiddenMenu = makeMainMenu(for: hiddenMain)
        func menuAction(_ title: String) -> NSMenuItem? {
            hiddenMenu.items.flatMap { $0.submenu?.items ?? [] }.first { $0.title == title }
        }
        check("with the section closed the snapshot menu commands still reach the window",
              ["Save Snapshot", "Restore Snapshot", "Quick Save State", "Quick Resume"].allSatisfy { title in
                  menuAction(title).map { item in item.target === hiddenMain && item.action.map { hiddenMain.responds(to: $0) } == true } == true })
        _ = NSApp.sendAction(menuAction("Save Snapshot")!.action!, to: hiddenMain, from: nil)
        check("Save Snapshot while closed does its work: it says to start the device", reported == ["Start the emulator first."] && !hiddenMain.advancedSectionView.isOpen)

        // The tour reaches the closed section through its header and skips nothing.
        let tourMain = try newMain()
        tourMain.window?.setContentSize(NSSize(width: 900, height: 620))
        tourMain.window?.contentView?.layoutSubtreeIfNeeded()
        let advancedTarget = tourMain.tourTargets().first { $0.0.id == "advanced" }?.1
        check("the tour's Advanced stop points at the section's header, which is always shown",
              advancedTarget === tourMain.advancedSectionView.header && !tourMain.advancedSectionView.isOpen
              && tourMain.tourTargets().count == 9)
        tourMain.startTour(.stepByStep)
        guard let closedTour = descendants(tourMain.window!.contentView!).compactMap({ $0 as? TourOverlay }).first else { fatalError("no tour") }
        var stops: [String] = []
        for _ in 0..<20 where tourMain.tourIsShowing {
            if let id = closedTour.visibleLabels.first?.stop.id { stops.append(id) }
            _ = closedTour.keyFilter(key(36, "\r", in: tourMain.window!))
        }
        check("the step-by-step tour shows the Advanced stop although the section is closed", stops.count == 9 && stops.contains("advanced"))
        tourMain.startTour(.map)
        guard let closedMap = descendants(tourMain.window!.contentView!).compactMap({ $0 as? TourOverlay }).first else { fatalError("no map") }
        tourMain.window?.contentView?.layoutSubtreeIfNeeded()
        check("the map names all nine controls with the section closed", closedMap.visibleLabels.count == 9 && closedMap.badges.filter { !$0.isHidden }.count == 9)
        try look(tourMain.window!, "14-map-advanced-closed", scope: { [closedMap] })
        closedMap.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0,
                                                     windowNumber: tourMain.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        // and open, at the smallest window: the map still names nine and keeps off the developer controls.
        tourMain.advancedSectionView.isOpen = true
        for size in [NSSize(width: 900, height: 620), NSSize(width: 1180, height: 840)] {
            tourMain.window?.setContentSize(size)
            tourMain.window?.contentView?.layoutSubtreeIfNeeded()
            tourMain.startTour(.map)
            guard let openMap = descendants(tourMain.window!.contentView!).compactMap({ $0 as? TourOverlay }).first else { fatalError("no map") }
            openMap.layoutSubtreeIfNeeded()
            let tag = "\(Int(size.width))x\(Int(size.height))"
            let labels = openMap.visibleLabels + openMap.extraCards
            var unnamedControls: [NSRect] = []
            func collect(_ v: NSView) { for c in v.subviews where !c.isHidden && c !== openMap { if c is NSButton || c is NSPopUpButton || (c as? NSTextField)?.isEditable == true { unnamedControls.append(openMap.convert(c.bounds, from: c)) }; collect(c) } }
            collect(tourMain.window!.contentView!)
            let named = tourMain.tourTargets().map { openMap.convert($0.1.bounds, from: $0.1) }
            let covering = labels.filter { c in unnamedControls.contains { u in c.frame.intersects(u) && !named.contains { $0.contains(u) } } }.map { $0.stop.id }
            check("map with Advanced open at \(tag): nine labels, inside, apart, and none covers a developer control \(covering)",
                  openMap.visibleLabels.count == 9 && labels.allSatisfy { openMap.bounds.contains($0.frame) }
                  && labels.indices.allSatisfy { i in labels.indices.allSatisfy { j in i >= j || !labels[i].frame.intersects(labels[j].frame) } }
                  && covering.isEmpty)
            try render(tourMain.window!, "15-map-advanced-open-\(tag)")
            openMap.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0,
                                                       windowNumber: tourMain.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }

        // Quick Resume in a damaged app asks for a reinstall; it does not talk about snapshots.
        let damaged = try newMain()
        var damagedReports: [String] = []
        damaged.onError = { damagedReports.append($0) }
        damaged.requireIntact = { throw RuntimeError(message: "Reinstall the app: bin/qemu-system-i386 is missing from it.") }
        damaged.quickResume()
        check("Quick Resume in a damaged app says to reinstall and names the file, before looking for snapshots",
              damagedReports == ["Reinstall the app: bin/qemu-system-i386 is missing from it."])
        damaged.requireIntact = {}
        damagedReports = []
        damaged.quickResume()
        check("with the app whole Quick Resume goes on as before (no device here, so it opens New Device and reports nothing)", damagedReports.isEmpty)

        // Dropping a package with the developer shell off: ask, explain, restart, install once ready.
        final class FakeGuest: PackageGuest {
            var running = true, isBusy = false, developerShellEnabled = false
            var restarts: [GuestOptions] = [], installed: [URL] = []
            var installResult: Result<String, Error> = .success("installed")
            func restart(with options: GuestOptions) { restarts.append(options); isBusy = true }
            func installIPK(at url: URL, completion: @escaping (Result<String, Error>) -> Void) { installed.append(url); completion(installResult) }
        }
        UserDefaults.standard.removeObject(forKey: "DeveloperShellEnabled")
        func dropRig() throws -> (MainWindowController, FakeGuest, () -> [String], () -> [NSAlert]) {
            let main = try newMain()
            let guest = FakeGuest()
            var errors: [String] = [], shown: [NSAlert] = []
            main.onError = { errors.append($0) }
            main.packageGuest = { guest }
            main.runAlert = { alert in shown.append(alert); return dropAnswer }
            return (main, guest, { errors }, { shown })
        }
        let package = URL(fileURLWithPath: "/tmp/does-not-exist/com.example.app_1.0_all.ipk")
        let other = URL(fileURLWithPath: "/tmp/does-not-exist/com.example.two_1.0_all.ipk")

        dropAnswer = .alertSecondButtonReturn   // Cancel
        var rig = try dropRig()
        rig.0.installDropped([package])
        let asked = rig.3().first
        check("dropping a package with the shell off asks first, in plain words, and installs nothing yet",
              rig.3().count == 1 && asked?.messageText == "Turn on the developer shell?" && rig.1.installed.isEmpty)
        check("the question has the fixed buttons and says it is a root shell inside the guest that needs a restart",
              asked?.buttons.map(\.title) == ["Turn On and Restart", "Cancel"]
              && asked?.informativeText.contains("root shell inside the guest") == true && asked?.informativeText.contains("restart") == true
              && asked?.informativeText.contains("com.example.app_1.0_all.ipk") == true)
        check("Cancel installs nothing, restarts nothing, and leaves the shell off everywhere",
              rig.1.installed.isEmpty && rig.1.restarts.isEmpty && rig.2().isEmpty
              && UserDefaults.standard.object(forKey: "DeveloperShellEnabled") == nil && !rig.0.developerShellIsOn)
        rig.0.guestBecameReady()
        check("and nothing is waiting: a later ready signal installs nothing", rig.1.installed.isEmpty)

        dropAnswer = .alertFirstButtonReturn    // Turn On and Restart
        rig = try dropRig()
        rig.0.installDropped([package, other])
        check("Turn On and Restart switches the shell on, restarts the guest with it and installs nothing yet",
              rig.1.restarts.count == 1 && rig.1.restarts[0].developerShell && rig.1.installed.isEmpty
              && UserDefaults.standard.bool(forKey: "DeveloperShellEnabled") && rig.0.developerShellIsOn && rig.2().isEmpty)
        rig.0.installDropped([other])
        check("a second drop while the restart is under way asks nothing and waits too", rig.3().count == 1 && rig.1.restarts.count == 1 && rig.1.installed.isEmpty)
        rig.1.developerShellEnabled = true; rig.1.isBusy = false
        rig.0.guestBecameReady()
        check("once the guest is ready every dropped package is installed, once each, in order",
              rig.1.installed == [package, other, other] && rig.2().isEmpty)
        rig.0.guestBecameReady()
        check("a later ready signal (another restart) installs nothing more", rig.1.installed.count == 3)

        rig = try dropRig()
        rig.0.installDropped([package])
        rig.0.guestFailed("The guest did not start.")
        rig.1.developerShellEnabled = true
        rig.0.guestBecameReady()
        check("a restart that fails installs nothing, then or later", rig.1.installed.isEmpty && rig.1.restarts.count == 1)
        UserDefaults.standard.removeObject(forKey: "DeveloperShellEnabled")

        rig = try dropRig()
        rig.0.installDropped([package])
        rig.0.stopEmulator()
        rig.1.developerShellEnabled = true
        rig.0.guestBecameReady()
        check("stopping the device while it waits cancels the install", rig.1.installed.isEmpty)
        UserDefaults.standard.removeObject(forKey: "DeveloperShellEnabled")

        rig = try dropRig()
        rig.1.developerShellEnabled = true
        rig.0.installDropped([package])
        check("with the shell already on a drop installs at once and asks nothing", rig.1.installed == [package] && rig.3().isEmpty && rig.1.restarts.isEmpty)

        rig = try dropRig()
        rig.1.running = false
        rig.0.installDropped([package])
        check("with no running device it still says to start it, and asks nothing",
              rig.2() == ["Start the emulator first."] && rig.3().isEmpty && rig.1.restarts.isEmpty)

        rig = try dropRig()
        rig.1.isBusy = true
        rig.0.installDropped([package])
        check("while the device is busy it says to wait and changes nothing", rig.3().isEmpty && rig.1.restarts.isEmpty && rig.1.installed.isEmpty
              && UserDefaults.standard.object(forKey: "DeveloperShellEnabled") == nil)
        UserDefaults.standard.removeObject(forKey: "DeveloperShellEnabled")

        // Outcomes that used to go only to the console, which sits in the Advanced section and
        // starts closed: each is shown in the window outside that section and on the status line.
        func shownOutside(_ main: MainWindowController, _ words: String) -> Bool {
            guard let note = label(containing: words, in: main.sidebarView) else { return false }
            return !note.isDescendant(of: main.advancedSectionView) && main.statusText.contains(words)
        }
        suite.set(false, forKey: Welcome.advancedOpenKey)
        UserDefaults.standard.removeObject(forKey: "DeveloperShellEnabled")
        let busyDrop = try dropRig()
        busyDrop.1.isBusy = true
        busyDrop.0.installDropped([package])
        check("a drop while the device is busy says so where it can be seen with Advanced closed",
              !busyDrop.0.advancedSectionView.isOpen && shownOutside(busyDrop.0, "drop the package again"))
        busyDrop.0.requireIntact = {}
        busyDrop.0.quickResume()
        check("Quick Resume while the device is busy says to wait, where it can be seen", shownOutside(busyDrop.0, "Wait for the current device operation"))
        UserDefaults.standard.removeObject(forKey: "DeveloperShellEnabled")

        let toggles = try newMain()
        let offlineBox = button("Offline guest network (blocks internet)", in: toggles.window!.contentView!)
        check("the offline checkbox says in its help that it takes effect after Restart",
              offlineBox?.toolTip?.contains("takes effect after Restart") == true && !(offlineBox?.isDescendant(of: toggles.advancedSectionView) ?? true))
        toggles.offlineChanged()
        check("with no device running, switching offline mode shows no note", label(containing: "takes effect after Restart", in: toggles.sidebarView) == nil)
        toggles.deviceIsRunning = { true }
        offlineBox?.performClick(nil)
        check("switching offline mode on a running device says, outside Advanced, that it takes effect after Restart",
              !toggles.advancedSectionView.isOpen && shownOutside(toggles, "takes effect after Restart"))
        toggles.startEmulator()
        check("Start on a running device says to stop it first, where it can be seen", shownOutside(toggles, "stop it first"))
        toggles.deviceIsRunning = { false }
        toggles.stopEmulator()
        check("stopping the device clears the note", label(containing: "stop it first", in: toggles.sidebarView) == nil
              && label(containing: "takes effect after Restart", in: toggles.sidebarView) == nil)
        UserDefaults.standard.removeObject(forKey: "OfflineMode")

        // MARK: 13. the update check

        func reply(_ tags: [String], page: String = "https://github.com/HEARTU2/webOSonmac/releases/tag/") -> Data {
            let list: [[String: Any]] = tags.map { ["tag_name": $0, "draft": false, "prerelease": false, "html_url": page + $0] }
            return try! JSONSerialization.data(withJSONObject: list)
        }
        let transport: UpdateTransport = {
            var t = UpdateTransport.production
            t.protocolClasses = [UpdateStub.self]
            return t
        }()
        var opened: [URL] = []
        var updateAlerts: [NSAlert] = []
        func updateMain(running: String? = "0.2.0") throws -> MainWindowController {
            let m = try newMain()
            m.updateTransport = transport
            m.runningVersion = running.flatMap { AppVersion($0) }
            m.openPage = { opened.append($0) }
            m.errorPasteboard = NSPasteboard(name: NSPasteboard.Name("webos-welcome-window-test-\(UUID().uuidString)"))
            m.runAlert = { alert in updateAlerts.append(alert); return .alertFirstButtonReturn }
            return m
        }
        func settle(_ seconds: Double = 0.4) { _ = pump(seconds) { false } }
        func resetUpdates() { UpdateStub.reset(); opened = []; updateAlerts = []; resetPreferences(); suite.removeObject(forKey: Welcome.skippedUpdateKey) }
        let launch = ["/Applications/App"]

        resetUpdates()
        UpdateStub.body = reply(["v0.3.0", "v0.1.0"])
        let found = try updateMain()
        check("a launch with nothing stored asks, in the background", found.startLaunchUpdateCheck(arguments: launch, environment: [:]) && !found.updateBannerIsShowing)
        check("the banner appears when the answer arrives, saying the version in plain words",
              pump { found.updateBannerIsShowing } && found.updateBannerText == "webOS on macOS 0.3.0 is available")
        check("it asked once, GET, the fixed address, and said only that it is webOSonmac",
              UpdateStub.requests == 1 && UpdateStub.last?.httpMethod == "GET"
              && UpdateStub.last?.url?.absoluteString == "https://api.github.com/repos/HEARTU2/webOSonmac/releases"
              && UpdateStub.last?.value(forHTTPHeaderField: "User-Agent") == "webOSonmac"
              && UpdateStub.last?.value(forHTTPHeaderField: "Cookie") == nil && UpdateStub.last?.value(forHTTPHeaderField: "Authorization") == nil
              && UpdateStub.last?.httpShouldHandleCookies == false)
        check("the banner has View release, Skip this version and a close control, all reachable by keyboard and named",
              found.updateBannerButtons.map(\.title).prefix(2) == ["View release", "Skip this version"] && found.updateBannerButtons.count == 3
              && found.updateBannerButtons.allSatisfy { !$0.refusesFirstResponder && $0.isEnabled && !($0.accessibilityLabel() ?? "").isEmpty }
              && found.updateBannerButtons[2].accessibilityLabel()?.hasPrefix("Close this notice") == true)
        check("nothing is stored just by showing it", suite.object(forKey: Welcome.skippedUpdateKey) == nil)
        found.window?.setContentSize(NSSize(width: 900, height: 620))
        // Every control must have room: a button squeezed to nothing is not clipped, it is gone.
        func bannerRoom(_ main: MainWindowController) -> (NSView, String) -> [String] {
            return { _, state in
                let bar = main.updateBannerView
                var problems: [String] = []
                for b in main.updateBannerButtons {
                    let frame = b.convert(b.bounds, to: bar)
                    if frame.width < 16 || frame.height < 12 || frame.minX < -0.5 || frame.maxX > bar.bounds.width + 0.5 || frame.midY < 0 || frame.midY > bar.bounds.height { problems.append("\(state): banner control '\(b.accessibilityLabel() ?? "")' has frame \(frame) in \(bar.bounds)") }
                }
                if let words = descendants(bar).compactMap({ $0 as? NSTextField }).first, words.intrinsicContentSize.width > words.frame.width + 0.5 {
                    problems.append("\(state): the banner's words are cut off (\(words.intrinsicContentSize.width) > \(words.frame.width))")
                }
                return problems
            }
        }
        try look(found.window!, "12-update-banner", scope: { [found.updateBannerView] }, extra: bannerRoom(found))
        found.updateBannerButtons[0].performClick(nil)
        check("View release opens the release page and nothing else", opened == [URL(string: "https://github.com/HEARTU2/webOSonmac/releases/tag/v0.3.0")!] && found.updateBannerIsShowing)
        found.updateBannerButtons[2].performClick(nil)
        check("the close control hides it and stores nothing", !found.updateBannerIsShowing && suite.object(forKey: Welcome.skippedUpdateKey) == nil)
        let next = try updateMain()
        next.startLaunchUpdateCheck(arguments: launch, environment: [:])
        check("closed for this launch only: the next launch shows it again", pump { next.updateBannerIsShowing })
        next.updateBannerButtons[1].performClick(nil)
        check("Skip this version hides it and stores that version", !next.updateBannerIsShowing && suite.string(forKey: Welcome.skippedUpdateKey) == "0.3.0")
        let skippedMain = try updateMain()
        UpdateStub.requests = 0
        skippedMain.startLaunchUpdateCheck(arguments: launch, environment: [:])
        settle()
        check("a skipped version is not shown again (the request is still made)", UpdateStub.requests == 1 && !skippedMain.updateBannerIsShowing)
        UpdateStub.body = reply(["v0.3.1", "v0.3.0"])
        let newer = try updateMain()
        newer.startLaunchUpdateCheck(arguments: launch, environment: [:])
        check("a newer version than the skipped one is shown", pump { newer.updateBannerIsShowing } && newer.updateBannerText == "webOS on macOS 0.3.1 is available")

        // When nothing is asked at all.
        resetUpdates()
        UpdateStub.body = reply(["v0.3.0"])
        suite.set(false, forKey: Welcome.checkForUpdatesKey)
        let off = try updateMain()
        check("with the preference off no request is made", !off.startLaunchUpdateCheck(arguments: launch, environment: [:]))
        suite.set(true, forKey: Welcome.checkForUpdatesKey)
        let others = try updateMain()
        check("no request in a command-line mode", !others.startLaunchUpdateCheck(arguments: launch + ["--list-devices"], environment: [:])
              && !others.startLaunchUpdateCheck(arguments: launch + ["--prepare-device", "2.2.4"], environment: [:])
              && !others.startLaunchUpdateCheck(arguments: launch + ["--auto-start"], environment: [:]))
        check("no request when WEBOS_DATA_ROOT is set", !others.startLaunchUpdateCheck(arguments: launch, environment: ["WEBOS_DATA_ROOT": "/Volumes/Scratch/data"]))
        let noVersion = try updateMain(running: nil)
        check("no request from a build without a version", !noVersion.startLaunchUpdateCheck(arguments: launch, environment: [:]))
        settle()
        check("not one request was made in any of them, and no banner showed", UpdateStub.requests == 0 && !off.updateBannerIsShowing && !others.updateBannerIsShowing && !noVersion.updateBannerIsShowing)
        let welcomeFlag = try updateMain()
        check("--welcome does not stop the check", welcomeFlag.startLaunchUpdateCheck(arguments: launch + ["--welcome"], environment: ["HOME": "/Volumes/Scratch/home"]))
        settle()

        // Errors at launch are silent.
        resetUpdates()
        func silent(_ name: String, _ arrange: () -> Void) throws {
            UpdateStub.reset(); updateAlerts = []; arrange()
            let m = try updateMain()
            var errors: [String] = []
            m.onError = { errors.append($0) }
            check("\(name): asked, and nothing at all was shown", m.startLaunchUpdateCheck(arguments: launch, environment: [:]))
            settle(0.6)
            check("\(name): no banner, no alert, no error message", !m.updateBannerIsShowing && updateAlerts.isEmpty && errors.isEmpty && UpdateStub.requests == 1)
        }
        try silent("offline") { UpdateStub.failure = .notConnectedToInternet }
        try silent("timed out") { UpdateStub.failure = .timedOut }
        try silent("rate limited") { UpdateStub.status = 403; UpdateStub.body = Data(#"{"message":"API rate limit exceeded"}"#.utf8) }
        try silent("a page that is not JSON") { UpdateStub.body = Data("<html>Sign in to Wi-Fi</html>".utf8) }
        try silent("a server error") { UpdateStub.status = 500 }

        // The answer finds things changed.
        resetUpdates()
        UpdateStub.body = reply(["v0.3.0"]); UpdateStub.delay = 0.3
        let late = try updateMain()
        late.startLaunchUpdateCheck(arguments: launch, environment: [:])
        suite.set(false, forKey: Welcome.checkForUpdatesKey)
        settle(0.8)
        check("turned off while the answer was on its way: nothing is shown", !late.updateBannerIsShowing && UpdateStub.requests == 1)
        suite.set(true, forKey: Welcome.checkForUpdatesKey)
        autoreleasepool {
            var gone: MainWindowController? = try? updateMain()
            gone?.startLaunchUpdateCheck(arguments: launch, environment: [:])
            gone = nil
        }
        settle(0.8)
        check("the window going away while the answer was on its way is harmless", true)

        // The banner and the tour offer together.
        resetUpdates()
        try seedTemplates("2.2.4")
        if deviceCount() == 0 { _ = try library.create(name: "Kept for the banner", version: "2.2.4") }
        UpdateStub.body = reply(["v0.3.0"])
        let stacked = try updateMain()
        stacked.window?.setContentSize(NSSize(width: 900, height: 620))
        let plainTop = { (m: MainWindowController) -> CGFloat in
            m.window!.contentView!.layoutSubtreeIfNeeded()
            return descendants(m.window!.contentView!).first { $0 is DisplayView }.map { $0.convert($0.bounds, to: m.window!.contentView!).maxY } ?? -1
        }
        let beforeAny = plainTop(stacked)
        stacked.presentLaunch()
        stacked.startLaunchUpdateCheck(arguments: launch, environment: [:])
        check("the tour offer and the banner can show together", pump { stacked.updateBannerIsShowing } && stacked.tourOfferIsShowing)
        do {
            let content = stacked.window!.contentView!
            content.layoutSubtreeIfNeeded()
            let banner = stacked.updateBannerView.frame, offer = stacked.noticeView[0].frame
            let bottom = plainTop(stacked)
            check("the banner is above the offer, neither covers the other, and the display begins below stacked",
                  banner.minY >= offer.maxY - 0.5 && bottom <= offer.minY + 0.5 && banner.height > 20 && offer.height > 20)
            _ = beforeAny
        }
        try look(stacked.window!, "12b-banner-and-offer", scope: { stacked.noticeView + [stacked.updateBannerView] }, extra: bannerRoom(stacked))
        stacked.updateBannerButtons[2].performClick(nil)
        stacked.tourOfferButtons.last?.performClick(nil)
        let emptyTop = plainTop(stacked)
        check("with stacked closed the display is back to where it was", abs(emptyTop - beforeAny) < 0.5)

        // Check for Updates…, from the app menu.
        resetUpdates()
        let manual = try updateMain()
        let appMenu = makeMainMenu(for: manual).items.first?.submenu
        let updatesItem = appMenu?.items.first { $0.title == "Check for Updates…" }
        check("the app menu has Check for Updates… that reaches the window", updatesItem != nil && updatesItem?.action == #selector(MainWindowController.checkForUpdates) && updatesItem?.target === manual)
        suite.set(false, forKey: Welcome.checkForUpdatesKey)
        suite.set("0.3.0", forKey: Welcome.skippedUpdateKey)
        UpdateStub.body = reply(["v0.3.0"])
        manual.checkForUpdates()
        check("a newer release is reported in an alert, whatever the preference and a skipped version",
              pump { !updateAlerts.isEmpty } && updateAlerts[0].messageText == "webOS on macOS 0.3.0 is available"
              && updateAlerts[0].buttons.map(\.title) == ["View release", "Not Now"] && updateAlerts[0].informativeText.contains("You have 0.2.0"))
        check("and View release, the first button, opens the page", opened == [URL(string: "https://github.com/HEARTU2/webOSonmac/releases/tag/v0.3.0")!])
        check("the alert is fixed words that say nothing is downloaded", updateAlerts[0].informativeText.contains("does not download or install anything by itself"))
        check("a manual check shows no banner of its own", !manual.updateBannerIsShowing)
        updateAlerts = []; UpdateStub.body = reply(["v0.2.0", "v0.1.0"])
        manual.checkForUpdates()
        check("up to date: says so with the version", pump { !updateAlerts.isEmpty } && updateAlerts[0].messageText == "You have the latest version, 0.2.0" && updateAlerts[0].buttons.map(\.title) == ["OK"])
        for (what, arrange, words) in [("offline", { UpdateStub.failure = .notConnectedToInternet }, "GitHub could not be reached"),
                                       ("a timeout", { UpdateStub.failure = .timedOut }, "did not answer within 5 seconds"),
                                       ("a server error", { UpdateStub.status = 500 }, "HTTP 500"),
                                       ("a reply that is not a list", { UpdateStub.body = Data("<html></html>".utf8) }, "was not a list of releases")] as [(String, () -> Void, String)] {
            updateAlerts = []; UpdateStub.reset(); arrange()
            manual.checkForUpdates()
            check("\(what): the error is reported in plain words with OK and Copy Details",
                  pump { !updateAlerts.isEmpty } && updateAlerts[0].messageText == "That did not work" && updateAlerts[0].informativeText.contains("Could not check for updates.")
                  && updateAlerts[0].informativeText.contains(words) && updateAlerts[0].buttons.map(\.title) == ["OK", "Copy Details"])
        }
        updateAlerts = []; UpdateStub.reset(); UpdateStub.failure = .notConnectedToInternet
        manual.runAlert = { alert in updateAlerts.append(alert); return .alertSecondButtonReturn }
        manual.checkForUpdates()
        check("Copy Details puts the message and the app's version on the clipboard",
              pump { !updateAlerts.isEmpty } && manual.errorPasteboard.string(forType: .string)?.contains("Could not check for updates. GitHub could not be reached") == true
              && manual.errorPasteboard.string(forType: .string)?.hasPrefix("Classic webOS ") == true)
        manual.runAlert = { alert in updateAlerts.append(alert); return .alertFirstButtonReturn }
        updateAlerts = []; UpdateStub.reset()
        let dev = try updateMain(running: nil)
        dev.checkForUpdates()
        check("a build with no version says so and asks nobody", UpdateStub.requests == 0 && updateAlerts.first?.messageText == "This build has no version number to compare")
        UpdateStub.reset(); updateAlerts = []; UpdateStub.delay = 0.3
        manual.checkForUpdates(); manual.checkForUpdates()
        check("pressing it twice while it waits asks once", pump { !updateAlerts.isEmpty } && UpdateStub.requests == 1)
        settle()
        check("the manual check works with WEBOS_DATA_ROOT set (it is only the automatic one that is held back)", {
            setenv("WEBOS_DATA_ROOT", "/Volumes/Scratch/data", 1); defer { unsetenv("WEBOS_DATA_ROOT") }
            UpdateStub.reset(); updateAlerts = []
            manual.checkForUpdates()
            return pump { !updateAlerts.isEmpty } && UpdateStub.requests == 1
        }())

        // Preferences.
        resetUpdates()
        let prefs = try updateMain()
        var prefsPanel: NSView?
        func updatesBox(_ alert: NSAlert) -> NSButton? { descendants(alert.accessoryView ?? NSView()).compactMap { $0 as? NSButton }.first { $0.title == WelcomeController.updatesTitle } }
        prefs.runAlert = { alert in
            prefsPanel = alert.accessoryView
            return .alertSecondButtonReturn
        }
        prefs.showPreferences()
        check("Preferences shows the same switch, on when nothing was stored", prefsPanel.map { descendants($0).compactMap { $0 as? NSButton }.contains { $0.title == "Check for updates when the app opens" && $0.state == .on } } == true)
        check("Cancel stores nothing", suite.object(forKey: Welcome.checkForUpdatesKey) == nil)
        prefs.runAlert = { alert in
            alert.layout()
            if let box = updatesBox(alert) { box.performClick(nil) }
            // The older rows of this panel are not what changed; only the new switch is measured. (The
            // panel is a fixed-size accessory, so its hint cannot grow when the harness scales the text.)
            if let hint = descendants(alert.accessoryView ?? NSView()).compactMap({ $0 as? NSTextField }).first(where: { $0.stringValue.hasPrefix("Asks GitHub") }) {
                alert.accessoryView?.layoutSubtreeIfNeeded()
                check("Preferences: the explanation of the switch is shown whole, not cut off", hint.frame.height >= hint.intrinsicContentSize.height - 1 && hint.frame.height > 25)
            }
            try? look(alert.window, "13-preferences-off", scope: { descendants(alert.accessoryView ?? NSView()).filter { ($0 as? NSButton)?.title == WelcomeController.updatesTitle } })
            return .alertFirstButtonReturn
        }
        prefs.showPreferences()
        check("turning it off in Preferences and pressing OK stores false", suite.object(forKey: Welcome.checkForUpdatesKey) as? Bool == false)
        prefs.runAlert = { alert in
            prefsPanel = alert.accessoryView
            check("Preferences opens with the stored choice", updatesBox(alert)?.state == .off)
            return .alertSecondButtonReturn
        }
        prefs.showPreferences()
        prefs.forceWelcome = true
        prefs.presentLaunch()
        check("the welcome window shows the choice made in Preferences", prefs.welcome?.updatesCheck.state == .off)
        prefs.welcome?.updatesCheck.performClick(nil)
        check("and one made there is stored for Preferences", suite.object(forKey: Welcome.checkForUpdatesKey) as? Bool == true)
        prefs.runAlert = { alert in
            if let box = updatesBox(alert) { box.performClick(nil) }
            return .alertFirstButtonReturn
        }
        prefs.showPreferences()
        check("turning it off in Preferences updates the visible welcome window", suite.object(forKey: Welcome.checkForUpdatesKey) as? Bool == false && prefs.welcome?.updatesCheck.state == .off)
        prefs.runAlert = { alert in
            alert.layout()
            try? look(alert.window, "13-preferences-on", scope: { descendants(alert.accessoryView ?? NSView()).filter { ($0 as? NSButton)?.title == WelcomeController.updatesTitle } })
            return .alertSecondButtonReturn
        }
        suite.set(true, forKey: Welcome.checkForUpdatesKey)
        prefs.showPreferences()

        let layout = (try? String(contentsOfFile: logPath)) ?? ""
        check("no Auto Layout warnings were logged", !layout.contains("Unable to simultaneously satisfy") && !layout.contains("NSLayoutConstraint"))
        let light = rendered.filter { $0.key.hasSuffix("-light") }, dark = rendered.filter { $0.key.hasSuffix("-dark") }
        check("each state drawn dark is darker than the same drawn light",
              !light.isEmpty && light.allSatisfy { name, value in (dark[name.replacingOccurrences(of: "-light", with: "-dark")] ?? 2) < value })
        ImageDownloader.stopAll()
        check("no download process is left", !alive("2.2.4") && !alive("1.4.5"))
        try? fm.removeItem(at: dataRoot)
        print(failures.isEmpty ? "Welcome window checks passed (headless; images in \(out.path))" : "\(failures.count) welcome window checks FAILED")
        exit(failures.isEmpty ? 0 : 1)
    }
}
