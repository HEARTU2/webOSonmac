// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let root = resolveRoot()
        let c = MainWindowController(root: root)
        controller = c
        buildMenu(for: c)
        c.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        if CommandLine.arguments.contains("--auto-start") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { c.startEmulator() }
        }
        if CommandLine.arguments.contains("--auto-quick-resume") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { c.quickResume() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private var quitWhenFinished = false

    /// Asks before cutting work short. Quitting happens later, if the user wants it.
    private func askAboutQuitting(_ controller: MainWindowController, pending: String) {
        let downloading = controller.downloading
        let alert = NSAlert()
        alert.messageText = "An operation is still running"
        alert.informativeText = pending + (downloading
            ? " Cancelling the download keeps your existing devices."
            : " Quitting now would cut it short. The app can quit as soon as it finishes.")
        alert.addButton(withTitle: downloading ? "Cancel Download and Quit" : "Quit When Finished")
        alert.addButton(withTitle: downloading ? "Keep Downloading" : "Don't Quit")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if downloading { controller.cancelDownload() }
        quitWhenFinished = true
        waitToQuit(controller, ignoringFailure: downloading)
    }

    private func waitToQuit(_ controller: MainWindowController, ignoringFailure: Bool) {
        whenIdle({ controller.pendingOperation != nil }) {
            self.quitWhenFinished = false
            // If the operation failed, stay open so the error can be read.
            if ignoringFailure || !controller.operationFailed { NSApp.terminate(nil) }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let controller, let pending = controller.pendingOperation {
            if !quitWhenFinished { askAboutQuitting(controller, pending: pending) }
            return .terminateCancel
        }
        guard let e = controller?.emulatorForTermination, e.running else { return .terminateNow }
        controller?.emulatorStop()
        DispatchQueue.global().async {
            // Long enough for the guest to save its data and QEMU to exit.
            let deadline = Date().addingTimeInterval(30)
            while e.running && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
            DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.emulatorStop()
    }

    private func buildMenu(for c: MainWindowController) {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let app = NSMenu()
        app.addItem(withTitle: "About Classic webOS", action: #selector(MainWindowController.showAbout), keyEquivalent: "")
        app.addItem(withTitle: "New Device…", action: #selector(MainWindowController.showSetup), keyEquivalent: "n")
        app.addItem(withTitle: "Device Library…", action: #selector(MainWindowController.manageDevices), keyEquivalent: "l")
        let prefs = app.addItem(withTitle: "Preferences…", action: #selector(MainWindowController.showPreferences), keyEquivalent: ",")
        prefs.target = c
        app.addItem(.separator())
        let quit = app.addItem(withTitle: "Quit Classic webOS", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        appItem.submenu = app
        for item in app.items { if item.target == nil { item.target = c } }

        main.addItem(makeEditMenuItem())

        let deviceItem = NSMenuItem()
        main.addItem(deviceItem)
        let device = NSMenu(title: "Device")
        device.addItem(withTitle: "Start", action: #selector(MainWindowController.startEmulator), keyEquivalent: "\r")
        device.addItem(withTitle: "Stop", action: #selector(MainWindowController.stopEmulator), keyEquivalent: ".")
        device.addItem(withTitle: "Restart", action: #selector(MainWindowController.restartEmulator), keyEquivalent: "r")
        device.addItem(withTitle: "Reset Guest", action: #selector(MainWindowController.resetEmulator), keyEquivalent: "R")
        device.addItem(.separator())
        device.addItem(withTitle: "Screenshot…", action: #selector(MainWindowController.takeScreenshot), keyEquivalent: "s")
        device.addItem(withTitle: "Fullscreen", action: #selector(MainWindowController.toggleFullscreen), keyEquivalent: "f")
        device.addItem(.separator())
        device.addItem(withTitle: "Save Snapshot", action: #selector(MainWindowController.saveSnapshot), keyEquivalent: "S")
        device.addItem(withTitle: "Restore Snapshot", action: #selector(MainWindowController.restoreSnapshot), keyEquivalent: "L")
        device.addItem(.separator())
        let qs = device.addItem(withTitle: "Quick Save State", action: #selector(MainWindowController.quickSave), keyEquivalent: "S")
        qs.keyEquivalentModifierMask = [.command, .option]
        let qr = device.addItem(withTitle: "Quick Resume", action: #selector(MainWindowController.quickResume), keyEquivalent: "R")
        qr.keyEquivalentModifierMask = [.command, .option]
        deviceItem.submenu = device
        for item in device.items where item.target == nil { item.target = c }

        let helpItem = NSMenuItem()
        main.addItem(helpItem)
        let help = NSMenu(title: "Help")
        help.addItem(withTitle: "Classic webOS Help", action: #selector(MainWindowController.showAbout), keyEquivalent: "?")
        helpItem.submenu = help
        for item in help.items where item.target == nil { item.target = c }

        NSApp.mainMenu = main
    }
}

// MARK: - Entry point

let args = CommandLine.arguments
if let index = args.firstIndex(of: "--prepare-device"), index + 1 < args.count {
    do {
        let library = DeviceLibrary(); try library.initialize()
        let version = args[index + 1]
        if let archiveIndex = args.firstIndex(of: "--archive"), archiveIndex + 1 < args.count {
            try library.prepareArchive(URL(fileURLWithPath: args[archiveIndex + 1]), version: version)
        }
        let nameIndex = args.firstIndex(of: "--name")
        let name = nameIndex.flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "webOS \(version)"
        let device = try library.create(name: name, version: version)
        print(String(data: try JSONEncoder().encode(device), encoding: .utf8)!)
        exit(0)
    } catch { print("FAIL \(error.localizedDescription)"); exit(1) }
}
if args.contains("--list-devices") {
    do { let library = DeviceLibrary(); try library.initialize(); print(String(data: try JSONEncoder().encode(library.records()), encoding: .utf8)!); exit(0) }
    catch { print("FAIL \(error.localizedDescription)"); exit(1) }
}
// Opening a window in answer to a test flag would look like a hung test.
if args.contains("--self-test") || args.contains("--runtime-self-test") {
    FileHandle.standardError.write(Data("Self-tests are not part of the app. Build them with scripts/build-selftest.sh.\n".utf8))
    exit(2)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
