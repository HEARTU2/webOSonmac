// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if SWIFT_PACKAGE
import EmulatorCore
#endif

/// Finds the external tools the app runs and the environment they run in.
///
/// An app may carry its tools in Contents/Resources/Tools. A folder chosen in
/// Preferences comes before them, and nothing else installed ever stands in for
/// them. An app built without them uses the installed tools, as developers do.
package enum RuntimeDependencies {
    package static let toolNames = ["qemu-system-i386", "qemu-img", "python3", "debugfs", "e2fsck"]
    private static let firmwareFiles = ["vgabios-stdvga.bin", "bios-256k.bin"]
    private static let installedDirectories = ["/opt/homebrew/bin", "/opt/homebrew/opt/e2fsprogs/sbin", "/usr/local/bin"]
    private static let systemDirectories = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    /// The tools carried inside this app, if it was built with them.
    package static var bundledTools: URL? {
        guard let tools = Bundle.main.resourceURL?.appendingPathComponent("Tools", isDirectory: true) else { return nil }
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: tools.path, isDirectory: &isFolder) && isFolder.boolValue ? tools : nil
    }
    private static var chosenTools: String? { UserDefaults.standard.string(forKey: "DependencyDirectory") }
    private static var inheritedPath: String? { ProcessInfo.processInfo.environment["PATH"] }

    // MARK: - Where tools are looked for

    /// The chosen folder and the carried tools: what the app prefers to anything else.
    private static func ownDirectories(selected: String?, bundled: URL?) -> [String] {
        let carried = bundled.map { tools in ["bin", "python/bin"].map { tools.appendingPathComponent($0).path } } ?? []
        return [selected ?? ""].filter { !$0.isEmpty } + carried
    }

    /// The folders tools are looked for in, best first.
    package static func searchDirectories(selected: String?, bundled: URL?) -> [String] {
        ownDirectories(selected: selected, bundled: bundled) + installedDirectories + systemDirectories
    }

    /// The PATH of child processes. An app that carries its tools leaves installed
    /// copies off it.
    package static func childDirectories(selected: String?, bundled: URL?, inherited: String?) -> [String] {
        if bundled != nil { return ownDirectories(selected: selected, bundled: bundled) + systemDirectories }
        let usual = searchDirectories(selected: selected, bundled: nil)
        // A developer's own PATH comes last, for tools installed somewhere else.
        let others = (inherited ?? "").split(separator: ":").map(String.init)
        return usual + others.filter { $0.hasPrefix("/") && !usual.contains($0) }
    }

    package static func executable(_ name: String, selected: String?, bundled: URL?, inherited: String?) -> String? {
        if name.contains("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        // A tool the app should carry is missed, not borrowed from elsewhere.
        let carried = bundled != nil && toolNames.contains(name)
        let directories = carried ? ownDirectories(selected: selected, bundled: bundled)
            : childDirectories(selected: selected, bundled: bundled, inherited: inherited)
        return directories.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    package static func executable(_ name: String) -> String? {
        executable(name, selected: chosenTools, bundled: bundledTools, inherited: inheritedPath)
    }

    // MARK: - Firmware

    /// The folder of QEMU's firmware: the chosen one, or else the one that belongs
    /// to the QEMU in use. An app that carries its tools looks no further.
    package static func firmwareDirectory(chosen: String?, selected: String?, bundled: URL?,
                                          environment: [String: String]) -> URL? {
        let qemu = executable("qemu-system-i386", selected: selected, bundled: bundled, inherited: environment["PATH"])
        /// Beside a QEMU, in the share folder of its own prefix.
        func beside(_ qemu: String) -> URL {
            URL(fileURLWithPath: qemu).resolvingSymlinksInPath().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("share/qemu")
        }
        var candidates = [chosen ?? ""].filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0) }
        if let bundled {
            if let qemu, let selected, qemu == selected + "/qemu-system-i386" { candidates.append(beside(qemu)) }
            candidates.append(bundled.appendingPathComponent("share/qemu"))
        } else {
            if let named = environment["QEMU_VGABIOS"] { candidates.append(URL(fileURLWithPath: named).deletingLastPathComponent()) }
            if let qemu { candidates.append(beside(qemu)) }
            candidates += ["/opt/homebrew/share/qemu", "/usr/local/share/qemu", "/usr/share/qemu"].map { URL(fileURLWithPath: $0) }
        }
        return candidates.first { directory in
            firmwareFiles.allSatisfy { fileExists(directory.appendingPathComponent($0)) }
        }
    }
    package static var firmwareDirectory: URL? {
        firmwareDirectory(chosen: UserDefaults.standard.string(forKey: "FirmwareDirectory"), selected: chosenTools,
                          bundled: bundledTools, environment: ProcessInfo.processInfo.environment)
    }

    // MARK: - The environment of child processes

    /// The only settings a child process takes from the caller: where the user is, the
    /// language and time zone, and this project's own (`WEBOS_…`, `QEMU_VGABIOS`).
    /// Everything else is left out, so that nothing the caller exported can change what
    /// a script, Python, OpenSSL or the dynamic linker loads or runs (for a shell:
    /// BASH_ENV, ENV, BASH_FUNC_…, SHELLOPTS, BASHOPTS, PS4, CDPATH, GLOBIGNORE).
    /// Proxy settings are not passed on either.
    private static let inheritedNames: Set<String> = ["HOME", "TMPDIR", "USER", "LOGNAME", "LANG", "TZ",
                                                       "__CF_USER_TEXT_ENCODING", "QEMU_VGABIOS"]
    private static let inheritedPrefixes = ["LC_", "WEBOS_"]

    /// `base` reduced to those settings, searching `search` for programs.
    package static func childEnvironment(_ base: [String: String], search: [String]) -> [String: String] {
        var env = base.filter { name, _ in
            inheritedNames.contains(name) || inheritedPrefixes.contains { name.hasPrefix($0) }
        }
        env["PATH"] = search.joined(separator: ":")
        env["PYTHONUNBUFFERED"] = "1"
        // Python writes nothing, which inside the app would break its signature,
        // and loads nothing the user installed for another Python.
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PYTHONNOUSERSITE"] = "1"
        return env
    }

    /// What every tool and script the app starts is given.
    package static func toolEnvironment(_ base: [String: String], selected: String?, bundled: URL?,
                                        firmware: URL?) -> [String: String] {
        var env = childEnvironment(base, search: childDirectories(selected: selected, bundled: bundled, inherited: base["PATH"]))
        // Tells the scripts not to fall back to installed tools.
        env["WEBOS_BUNDLED_TOOLS"] = bundled?.path
        if bundled != nil {
            // The scripts must find the same tools and firmware as the app.
            env["WEBOS_E2FS_BIN"] = nil
            env["QEMU_VGABIOS"] = nil
        }
        if let firmware { env["QEMU_VGABIOS"] = firmware.appendingPathComponent("vgabios-stdvga.bin").path }
        return env
    }
    package static var environment: [String: String] {
        toolEnvironment(ProcessInfo.processInfo.environment, selected: chosenTools, bundled: bundledTools,
                        firmware: firmwareDirectory)
    }

    // MARK: - Saved states

    /// How a saved state names the emulator that made it. The app's own is the same
    /// emulator wherever the app has been moved to; its contents are compared too.
    package static func snapshotBinaryName(_ binary: URL, bundled: URL?) -> String {
        let path = binary.resolvingSymlinksInPath().path
        if let bundled, path.hasPrefix(bundled.resolvingSymlinksInPath().path + "/") { return "bundled" }
        return path
    }

    // MARK: - What the About window says

    /// Whose the tools are, and where an app that carries them keeps their licences.
    package static func aboutTools(bundled: Bool) -> String {
        bundled ? "QEMU and its firmware, the filesystem tools, Python and the libraries they use are included, "
            + "under their own licences. The licence texts are inside this application, in "
            + "Contents/Resources/Licences. Releases publish the matching sources."
            : "QEMU and filesystem tools are external dependencies. Their providers retain their original licenses."
    }

    // MARK: - What is missing

    /// What an app that carries its tools lacks, tools first. A file is not asked
    /// for if a chosen tools or firmware folder is used in its place.
    package static func damage(selected: String?, bundled: URL, firmware: URL?) -> [String] {
        let programs = toolNames.map { ($0 == "python3" ? "python/bin/" : "bin/") + $0 }
        let carriedFirmware = bundled.appendingPathComponent("share/qemu")
        // COMPONENTS.json lists every file the app was given.
        let listing = (try? Data(contentsOf: bundled.appendingPathComponent("COMPONENTS.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        var files = programs + firmwareFiles.map { "share/qemu/" + $0 }
        files += listing.map { $0.keys.sorted().filter { !files.contains($0) } } ?? ["COMPONENTS.json"]
        func chosen(_ name: String) -> Bool {
            guard let selected, !selected.isEmpty else { return false }
            return FileManager.default.isExecutableFile(atPath: selected + "/" + name)
        }
        func replaced(_ file: String) -> Bool {
            switch file.prefix(while: { $0 != "/" }) {
            case "bin": return chosen(URL(fileURLWithPath: file).lastPathComponent)
            case "lib": return toolNames.filter { $0 != "python3" }.allSatisfy(chosen)
            case "python": return chosen("python3")
            case "share": return firmware.map { $0.standardizedFileURL.path != carriedFirmware.standardizedFileURL.path } ?? false
            default: return false
            }
        }
        return files.filter { file in
            let path = bundled.appendingPathComponent(file).path
            let there = programs.contains(file) ? FileManager.default.isExecutableFile(atPath: path)
                : FileManager.default.fileExists(atPath: path)
            return !there && !replaced(file)
        }.map { "Reinstall the app: \($0) is missing from it." }
    }

    package static var missing: [String] {
        if let bundledTools { return damage(selected: chosenTools, bundled: bundledTools, firmware: firmwareDirectory) }
        var tools = toolNames.filter { executable($0) == nil }
        if firmwareDirectory == nil { tools.append("QEMU firmware directory (BIOS and SeaVGABIOS)") }
        return tools
    }

    /// One sentence or two saying why tools cannot be used, or nil if they can.
    package static func problem(missing: [String], bundled: Bool) -> String? {
        guard let first = missing.first else { return nil }
        if !bundled { return "Missing tools: \(missing.joined(separator: ", ")). Open Dependencies to configure them." }
        let more = missing.count - 1
        return more == 0 ? first : "\(first) (\(more) more \(more == 1 ? "file is" : "files are") missing too.)"
    }
    /// The placement problem comes first: with it, no tool can be run at all.
    package static func problem(placement: String?, missing: [String], bundled: Bool) -> String? {
        placement ?? problem(missing: missing, bundled: bundled)
    }
    package static var problem: String? {
        problem(placement: placementProblem, missing: missing, bundled: bundledTools != nil)
    }

    /// A ':' in the app's folder or in a chosen tools folder would split the PATH that
    /// scripts are given (its folders are joined with ':'), so the app says what to do
    /// rather than run its tools with a broken PATH.
    package static func placementProblem(selected: String?, bundled: URL?) -> String? {
        if let bundled, bundled.path.contains(":") {
            // Finder shows a ':' in a name as '/'.
            return "Move the app to a folder whose name has no \u{201C}/\u{201D} or \u{201C}:\u{201D} in it (for example Applications), then open it again. "
                + "Its tools cannot run from \(bundled.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path)."
        }
        if let selected, selected.contains(":") {
            return "The tools folder you chose, \(selected), has \u{201C}:\u{201D} in its name (\u{201C}/\u{201D} in Finder), which the tools cannot be run from. "
                + "Choose another folder in Dependencies, or use the tools built into this app."
        }
        return nil
    }
    package static var placementProblem: String? { placementProblem(selected: chosenTools, bundled: bundledTools) }

    /// Refuses to start anything from an app whose own tools are incomplete, or from a
    /// folder whose name would break the tools' PATH.
    package static func requireIntact() throws {
        if let placementProblem { throw RuntimeError(message: placementProblem) }
        if bundledTools != nil, let problem { throw RuntimeError(message: problem) }
    }

    // MARK: - Which tools are in use

    /// Says which tools and firmware the app uses: its own, or a folder chosen
    /// earlier (a folder chosen in 0.1.0 still comes first).
    package static func inUse(selected: String?, firmware: String?, bundled: Bool) -> [String] {
        let tools = (selected ?? "").isEmpty ? nil : selected
        let rom = (firmware ?? "").isEmpty ? nil : firmware
        let toolLine: String
        switch (tools, bundled) {
        case let (folder?, true): toolLine = "Tools in use: the folder you chose, \(folder), instead of the ones built into this app."
        case let (folder?, false): toolLine = "Tools in use: the folder you chose, \(folder)."
        case (nil, true): toolLine = "Tools in use: the ones built into this app."
        case (nil, false): toolLine = "Tools in use: the ones found on this Mac."
        }
        let romLine: String
        switch (rom, bundled) {
        case let (folder?, true): romLine = "Firmware in use: the folder you chose, \(folder), instead of the one built into this app."
        case let (folder?, false): romLine = "Firmware in use: the folder you chose, \(folder)."
        case (nil, true): romLine = "Firmware in use: the one built into this app."
        case (nil, false): romLine = "Firmware in use: the one found on this Mac."
        }
        return [toolLine, romLine]
    }
    package static var inUse: [String] {
        inUse(selected: chosenTools, firmware: UserDefaults.standard.string(forKey: "FirmwareDirectory"), bundled: bundledTools != nil)
    }
    /// Whether a tools or firmware folder chosen earlier is still in force.
    package static func hasChosenFolder(defaults: UserDefaults = .standard) -> Bool {
        ["DependencyDirectory", "FirmwareDirectory"].contains { !(defaults.string(forKey: $0) ?? "").isEmpty }
    }
    /// Forgets the tools and firmware folders chosen earlier, so the app's own are used.
    package static func useBuiltInTools(defaults: UserDefaults = .standard) {
        for key in ["DependencyDirectory", "FirmwareDirectory"] { defaults.removeObject(forKey: key) }
    }

    package static var report: String {
        var lines = toolNames.map { "\($0): \(executable($0) ?? "MISSING")" }
        lines.append("QEMU firmware: \(firmwareDirectory?.path ?? "MISSING")")
        if bundledTools != nil, let problem { lines.append(problem) }
        return lines.joined(separator: "\n")
    }
}
