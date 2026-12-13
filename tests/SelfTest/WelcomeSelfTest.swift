// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

/// What the welcome screen decides after setup that did not finish, and how the app
/// names the tools it uses. Fixture only: no download, no vendor image, no machine.
func runWelcomeChecks(fixture: URL, check: (String, @autoclosure () throws -> Bool) throws -> Void) throws {
    let fm = FileManager.default
    func decision(_ library: DeviceLibrary) throws -> Welcome {
        Welcome.decide(deviceCount: try library.records().count, welcomeSeen: false, tourOffered: false)
    }

    // A new person's library, then setup that fails, then work cut short.
    let root = fixture.appendingPathComponent("welcome library \(UUID().uuidString)", isDirectory: true)
    let library = DeviceLibrary(root: root)
    try library.initialize()
    try check("a new library shows the welcome and has no device", try decision(library) == .welcome && (try library.records()).isEmpty)

    let notAnArchive = root.appendingPathComponent("not-an-archive.ova")
    try Data("this is not an SDK archive".utf8).write(to: notAnArchive)
    var refused = false
    do { try library.prepareArchive(notAnArchive, version: "2.2.4") } catch { refused = true }
    let reopened = DeviceLibrary(root: root)
    try reopened.initialize()
    try check("after a failed archive preparation the welcome shows again and no device exists",
              refused && (try decision(reopened)) == .welcome && (try reopened.records()).isEmpty && reopened.recoveryNotes.isEmpty)

    // A creation that stopped between staging and the single rename that publishes it.
    let unfinished = library.staging.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
    try library.privateDirectory(unfinished.appendingPathComponent("images/work"))
    try Data("half a disk".utf8).write(to: unfinished.appendingPathComponent("images/work/webos224-devshell.qcow2"))
    try Data("{}".utf8).write(to: unfinished.appendingPathComponent("device.json"))
    let afterQuit = DeviceLibrary(root: root)
    try afterQuit.initialize()
    try check("after a creation cut short there is still no device and the welcome shows again",
              (try decision(afterQuit)) == .welcome && (try afterQuit.records()).isEmpty)
    try check("the unfinished files are kept for the recovery note, not deleted",
              afterQuit.recoveryNotes.count == 1 && !fileExists(unfinished)
              && ((try? fm.contentsOfDirectory(at: afterQuit.interrupted, includingPropertiesForKeys: nil))?.count ?? 0) == 1)
    try check("a person who has devices is not shown the welcome again, only offered the tour once",
              Welcome.decide(deviceCount: 1, welcomeSeen: false, tourOffered: false) == .offerTour
              && Welcome.decide(deviceCount: 1, welcomeSeen: false, tourOffered: true) == .nothing)

    // Which tools are in use, said plainly.
    let built = RuntimeDependencies.inUse(selected: nil, firmware: nil, bundled: true)
    try check("built-in tools and firmware are named as built in",
              built == ["Tools in use: the ones built into this app.", "Firmware in use: the one built into this app."])
    let chosen = RuntimeDependencies.inUse(selected: "/Volumes/Old Tools", firmware: "/Volumes/Old Firmware", bundled: true)
    try check("a folder chosen earlier is named, with its path, as the one used instead",
              chosen[0].contains("/Volumes/Old Tools") && chosen[0].contains("instead of the ones built into this app")
              && chosen[1].contains("/Volumes/Old Firmware") && chosen[1].contains("instead of the one built into this app"))
    try check("an empty chosen folder counts as none",
              RuntimeDependencies.inUse(selected: "", firmware: "", bundled: true) == built)
    try check("an app without built-in tools says tools come from this Mac",
              RuntimeDependencies.inUse(selected: nil, firmware: nil, bundled: false)[0].contains("found on this Mac"))
    let suite = "webos-welcome-selftest-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("/x", forKey: "DependencyDirectory"); defaults.set("/y", forKey: "FirmwareDirectory"); defaults.set(true, forKey: "Other")
    RuntimeDependencies.useBuiltInTools(defaults: defaults)
    try check("Use Built-in Tools forgets both chosen folders and nothing else",
              defaults.string(forKey: "DependencyDirectory") == nil && defaults.string(forKey: "FirmwareDirectory") == nil
              && defaults.bool(forKey: "Other"))
}
