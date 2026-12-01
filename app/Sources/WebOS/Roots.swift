// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if SWIFT_PACKAGE
import EmulatorCore
#endif

// MARK: - Root resolution

package func resolveRoot() -> URL {
    // Explicit development mode is retained for regression work; installed apps
    // always use their own data directory and bundled runtime.
    if let override = ProcessInfo.processInfo.environment["WEBOS_ROOT"] {
        return URL(fileURLWithPath: override, isDirectory: true)
    }
    if let index = CommandLine.arguments.firstIndex(of: "--device"), index + 1 < CommandLine.arguments.count,
       let id = UUID(uuidString: CommandLine.arguments[index + 1]) {
        return DeviceLibrary().location(id)
    }
    if DeviceLibrary.bundledRuntime != nil { return DeviceLibrary.defaultRoot.appendingPathComponent("Sources") }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
}
