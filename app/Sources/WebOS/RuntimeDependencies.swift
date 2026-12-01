// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if SWIFT_PACKAGE
import EmulatorCore
#endif

package enum RuntimeDependencies {
    private static var searchPath: String {
        let selected = UserDefaults.standard.string(forKey: "DependencyDirectory") ?? ""
        return [selected, "/opt/homebrew/bin", "/opt/homebrew/opt/e2fsprogs/sbin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].filter { !$0.isEmpty }.joined(separator: ":")
    }
    package static func executable(_ name: String) -> String? {
        if name.contains("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        return searchPath.split(separator: ":").map { String($0) + "/" + name }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    package static var firmwareDirectory: URL? {
        var candidates: [URL] = []
        if let selected = UserDefaults.standard.string(forKey: "FirmwareDirectory") { candidates.append(URL(fileURLWithPath: selected)) }
        if let explicit = ProcessInfo.processInfo.environment["QEMU_VGABIOS"] { candidates.append(URL(fileURLWithPath: explicit).deletingLastPathComponent()) }
        if let qemu = executable("qemu-system-i386") {
            let prefix = URL(fileURLWithPath: qemu).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
            candidates.append(prefix.appendingPathComponent("share/qemu"))
        }
        candidates += ["/opt/homebrew/share/qemu", "/usr/local/share/qemu", "/usr/share/qemu"].map { URL(fileURLWithPath: $0) }
        return candidates.first { directory in
            ["vgabios-stdvga.bin", "bios-256k.bin"].allSatisfy { fileExists(directory.appendingPathComponent($0)) }
        }
    }
    package static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath
        env["PYTHONUNBUFFERED"] = "1"
        if let firmwareDirectory { env["QEMU_VGABIOS"] = firmwareDirectory.appendingPathComponent("vgabios-stdvga.bin").path }
        return env
    }
    package static var missing: [String] {
        var tools = ["qemu-system-i386", "qemu-img", "python3", "debugfs", "e2fsck"].filter { executable($0) == nil }
        if firmwareDirectory == nil { tools.append("QEMU firmware directory (BIOS and SeaVGABIOS)") }
        return tools
    }
    package static var report: String {
        (["qemu-system-i386", "qemu-img", "python3", "debugfs", "e2fsck"].map { "\($0): \(executable($0) ?? "MISSING")" } + ["QEMU firmware: \(firmwareDirectory?.path ?? "MISSING")"]).joined(separator: "\n")
    }
}
