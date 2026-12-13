// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// The app's menu bar. Kept apart from the launch code so that it can be examined
/// without starting the app.
func makeMainMenu(for c: MainWindowController) -> NSMenu {
    let main = NSMenu()

    let appItem = NSMenuItem()
    main.addItem(appItem)
    let app = NSMenu()
    app.addItem(withTitle: "About Classic webOS", action: #selector(MainWindowController.showAbout), keyEquivalent: "")
    app.addItem(withTitle: "Check for Updates…", action: #selector(MainWindowController.checkForUpdates), keyEquivalent: "")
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
    // Reopens the welcome window; the tour's last card names this item.
    help.addItem(withTitle: "Welcome", action: #selector(MainWindowController.showWelcome), keyEquivalent: "")
    helpItem.submenu = help
    for item in help.items where item.target == nil { item.target = c }

    return main
}
