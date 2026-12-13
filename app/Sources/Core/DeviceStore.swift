// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

package struct DeviceRecord: Codable {
    package let id: UUID
    package var name: String
    package let version: String
    package let created: Date
    package var lastUsed: Date?

    package init(id: UUID, name: String, version: String, created: Date, lastUsed: Date?) {
        self.id = id
        self.name = name
        self.version = version
        self.created = created
        self.lastUsed = lastUsed
    }
}

package struct RuntimeError: LocalizedError {
    package let message: String
    package init(message: String) { self.message = message }
    package var errorDescription: String? { message }
}

/// Finds the external tools a platform needs and the environment they run in.
package protocol ToolProvider {
    func executable(_ name: String) -> String?
    var environment: [String: String] { get }
}

/// A folder of devices that is safe to interrupt: devices are built aside and
/// appear complete or not at all, and nothing holding user data is deleted.
/// What a device contains is the platform's business.
///
/// Device data is deliberately outside the app bundle and any development checkout.
package final class DeviceStore {
    package let root: URL
    package var devices: URL { root.appendingPathComponent("Devices") }
    /// Devices are built here and appear in `devices` only once complete.
    package var staging: URL { root.appendingPathComponent("Staging") }
    package var interrupted: URL { root.appendingPathComponent("Interrupted Operations") }
    package private(set) var recoveryNotes: [String] = []
    package private(set) var recordWarnings: [String] = []

    private let tools: ToolProvider
    private let executionNamespace: String
    private let busyMessage: String
    private let fm = FileManager.default
    private let mutationMutex = NSRecursiveLock()
    private var mutationDepth = 0
    private var mutationFD: Int32 = -1

    /// `executionNamespace` names the folder in /tmp whose lock keeps storage
    /// changes and running machines apart.
    package init(root: URL, tools: ToolProvider, executionNamespace: String, busyMessage: String) {
        self.root = root
        self.tools = tools
        self.executionNamespace = executionNamespace
        self.busyMessage = busyMessage
    }

    // MARK: - Locks

    package func beginMutation() throws {
        mutationMutex.lock()
        if mutationDepth == 0 {
            mutationFD = Darwin.open(root.appendingPathComponent("library.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
            guard mutationFD >= 0, flock(mutationFD, LOCK_EX | LOCK_NB) == 0 else {
                if mutationFD >= 0 { Darwin.close(mutationFD) }; mutationFD = -1
                mutationMutex.unlock()
                throw RuntimeError(message: "The device library is busy in another process. Wait for that operation to finish.")
            }
        }
        mutationDepth += 1
    }

    package func endMutation() {
        mutationDepth -= 1
        if mutationDepth == 0 { flock(mutationFD, LOCK_UN); Darwin.close(mutationFD); mutationFD = -1 }
        mutationMutex.unlock()
    }

    /// Hold this while changing disks that a running machine could be using.
    package func executionLease() throws -> VMExecutionLock {
        let base = URL(fileURLWithPath: "/tmp", isDirectory: true)
        try SecureIPC.prepare(base: base, namespace: executionNamespace, device: "library")
        return try VMExecutionLock(directory: base.appendingPathComponent(executionNamespace), busyMessage: busyMessage)
    }

    // MARK: - Folders and records

    package func privateDirectory(_ path: URL) throws {
        try fm.createDirectory(at: path, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
    }

    /// Anything left in `staging` belongs to an operation that never finished,
    /// possibly including the previous data of a device being reset. Keep all of
    /// it for the owner; never delete it. If another process holds the library,
    /// its work may still be running, so leave it alone.
    package func setAsideInterruptedWork() throws {
        recoveryNotes = []
        guard fileExists(staging) else { return }
        do { try beginMutation() } catch { return }
        defer { endMutation() }
        for item in try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil) {
            try privateDirectory(interrupted)
            let kept = interrupted.appendingPathComponent("\(item.lastPathComponent)-\(UUID().uuidString.lowercased())")
            try fm.moveItem(at: item, to: kept)
            recoveryNotes.append("An earlier device operation did not finish. Its files were kept at \(kept.path).")
        }
    }

    package func location(_ id: UUID) -> URL { devices.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true) }

    package func records() throws -> [DeviceRecord] {
        recordWarnings = []
        guard fileExists(devices) else { return [] }
        var records: [DeviceRecord] = []
        for directory in try fm.contentsOfDirectory(at: devices, includingPropertiesForKeys: nil) where UUID(uuidString: directory.lastPathComponent) != nil {
            do {
                let record = try JSONDecoder().decode(DeviceRecord.self, from: Data(contentsOf: directory.appendingPathComponent("device.json")))
                guard record.id.uuidString.lowercased() == directory.lastPathComponent.lowercased() else { throw RuntimeError(message: "Device identifier differs from its directory.") }
                records.append(record)
            } catch { recordWarnings.append("Device metadata needs repair at \(directory.path): \(error.localizedDescription). Its disk files were preserved.") }
        }
        return records.sorted { $0.created < $1.created }
    }

    package func save(_ record: DeviceRecord) throws {
        try beginMutation(); defer { endMutation() }
        let path = location(record.id)
        try privateDirectory(path)
        try write(record, in: path)
    }

    private func write(_ record: DeviceRecord, in folder: URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: folder.appendingPathComponent("device.json"), options: .atomic)
    }

    // MARK: - Building and replacing devices

    /// Builds a complete device, including any copied data, in a staging folder.
    /// `build` fills the folder and returns the disks that must be on storage
    /// before the device can appear. On failure only that new folder is removed.
    package func stage(_ record: DeviceRecord, build: (URL) throws -> [URL]) throws -> URL {
        try privateDirectory(staging)
        let work = staging.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        do {
            for disk in try build(work) {
                let handle = try FileHandle(forUpdating: disk); defer { try? handle.close() }
                try handle.synchronize()
            }
            try write(record, in: work)
            return work
        } catch {
            try? fm.removeItem(at: work)
            throw error
        }
    }

    /// A single rename makes a finished device visible.
    package func publish(_ work: URL, as record: DeviceRecord) throws {
        do { try fm.moveItem(at: work, to: location(record.id)) }
        catch { try? fm.removeItem(at: work); throw error }
    }

    /// Refuse to change storage that is in use or damaged.
    package func requireStopped(_ device: DeviceRecord, disks: () throws -> [URL]) throws {
        let state = location(device.id).appendingPathComponent("state")
        for file in (try? fm.contentsOfDirectory(at: state, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "pid" {
            if let pid = RunningMachine.running(pidFile: file) {
                throw RuntimeError(message: "Stop this device before changing its storage (PID \(pid)).")
            }
        }
        for disk in try disks() where fileExists(disk) {
            try command("qemu-img", ["check", "-f", "qcow2", disk.path])
        }
        // qemu-img refuses a write-locked disk if a stale/missing pidfile exists.
    }

    /// Moves a device aside, where it can be recovered.
    package func remove(_ device: DeviceRecord) throws {
        let trash = root.appendingPathComponent("Removed Devices")
        try privateDirectory(trash)
        try fm.moveItem(at: location(device.id), to: trash.appendingPathComponent(device.id.uuidString.lowercased()))
    }

    /// Exchanges a device's data for a newly staged build and keeps the old data.
    package func replace(_ device: DeviceRecord, staging build: () throws -> URL) throws {
        let backup = root.appendingPathComponent("Reset Backups")
        try privateDirectory(backup)
        let work = try build()
        // Exchange old and new in one step, so the device is never missing.
        guard renamex_np(work.path, location(device.id).path, UInt32(RENAME_SWAP)) == 0 else {
            let failure = errnoMessage("replace device storage")
            try? fm.removeItem(at: work)
            throw failure
        }
        // `work` now holds the previous device data and must never be deleted.
        let preserved = backup.appendingPathComponent("\(device.id.uuidString.lowercased())-\(UUID().uuidString.lowercased())")
        do { try fm.moveItem(at: work, to: preserved) }
        catch { throw RuntimeError(message: "The device was reset. Its previous data is safe at \(work.path) and will be moved to Interrupted Operations at the next launch.") }
    }

    // MARK: - Copying

    package func copyDisk(_ input: URL, over output: URL) throws {
        let temporary = URL(fileURLWithPath: output.path + ".copy")
        try command("qemu-img", ["convert", "-f", "qcow2", "-O", "qcow2", input.path, temporary.path])
        _ = try fm.replaceItemAt(output, withItemAt: temporary)
    }

    /// Copies a shared source file or folder so that it is either whole or absent.
    package func installCopy(_ source: URL, at destination: URL) throws {
        let partial = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).partial-\(UUID().uuidString)")
        do {
            try fm.copyItem(at: source, to: partial)
            try fm.moveItem(at: partial, to: destination)
        } catch { try? fm.removeItem(at: partial); throw error }
    }

    package func storage(_ device: DeviceRecord) -> Int64 {
        guard let items = fm.enumerator(at: location(device.id), includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return 0 }
        var bytes: Int64 = 0
        for case let url as URL in items {
            if let value = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isSymbolicLinkKey]), value.isSymbolicLink != true {
                bytes += Int64(value.totalFileAllocatedSize ?? 0)
            }
        }
        return bytes
    }

    // MARK: - Tools

    @discardableResult package func command(_ name: String, _ arguments: [String], environment: [String: String] = [:], output: ((String) -> Void)? = nil) throws -> String {
        guard let executable = tools.executable(name) else { throw RuntimeError(message: "Missing \(name). Open Setup → Dependencies and choose a folder containing the required tools.") }
        let p = Process(); p.executableURL = URL(fileURLWithPath: executable); p.arguments = arguments
        p.environment = tools.environment.merging(environment) { _, new in new }
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        try p.run()
        var data = Data()
        var undelivered = Data()  // the start of a character whose end has not arrived yet
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            if let output {
                // A chunk can end inside a multi-byte character: pass on whole characters only.
                undelivered.append(chunk)
                var keep = 0
                while keep < 3, keep < undelivered.count, String(data: undelivered.dropLast(keep), encoding: .utf8) == nil { keep += 1 }
                if String(data: undelivered.dropLast(keep), encoding: .utf8) == nil { keep = 0 }
                output(String(decoding: undelivered.dropLast(keep), as: UTF8.self))
                undelivered = Data(undelivered.suffix(keep))
            }
        }
        if let output, !undelivered.isEmpty { output(String(decoding: undelivered, as: UTF8.self)) }
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard p.terminationStatus == 0 else { throw RuntimeError(message: "\(name) failed (\(p.terminationStatus)):\n\(String(text.suffix(6000)))") }
        return text
    }
}
