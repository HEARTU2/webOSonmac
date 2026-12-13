// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import CryptoKit
#if SWIFT_PACKAGE
import EmulatorCore
#endif

/// The external tools webOS device setup uses.
private struct WebOSTools: ToolProvider {
    func executable(_ name: String) -> String? { RuntimeDependencies.executable(name) }
    var environment: [String: String] { RuntimeDependencies.environment }
}

/// webOS devices: shared compatibility templates built from the SDK archives, and
/// devices that overlay them. Safe storage is the shared `DeviceStore`'s.
package final class DeviceLibrary {
    private let store: DeviceStore
    private let fm = FileManager.default

    package var root: URL { store.root }
    package var sources: URL { root.appendingPathComponent("Sources") }
    package var devices: URL { store.devices }
    package var staging: URL { store.staging }
    package var interrupted: URL { store.interrupted }
    package var recoveryNotes: [String] { store.recoveryNotes }
    package var recordWarnings: [String] { store.recordWarnings }

    package init(root: URL = DeviceLibrary.defaultRoot) {
        store = DeviceStore(root: root, tools: WebOSTools(), executionNamespace: "classic-webos-\(getuid())",
                            busyMessage: ProjectPaths.busyMessage)
    }

    package static var defaultRoot: URL {
        if let override = ProcessInfo.processInfo.environment["WEBOS_DATA_ROOT"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Classic webOS", isDirectory: true)
    }
    package static var bundledRuntime: URL? {
        let url = Bundle.main.resourceURL?.appendingPathComponent("Runtime", isDirectory: true)
        return url.flatMap { fileExists($0.appendingPathComponent("configs/versions.json")) ? $0 : nil }
    }
    package func initialize() throws {
        try privateDirectory(root)
        try privateDirectory(devices)
        try installRuntime(at: sources)
        try store.setAsideInterruptedWork()
    }

    package func installRuntime(from source: URL? = nil, at destination: URL) throws {
        guard let runtime = source ?? Self.bundledRuntime else {
            throw RuntimeError(message: "This application is missing its runtime resources. Reinstall the complete .app bundle.")
        }
        try privateDirectory(destination)
        // Refresh only files present in the signed, bundled runtime manifest.
        // Generated ROMs, images, snapshots and user metadata remain untouched.
        var manifest: [String: String] = [:]
        // Names relative to the folder, so that they stay right when it is reached
        // through a symbolic link. Links inside it are not followed.
        for relative in try fm.subpathsOfDirectory(atPath: runtime.resolvingSymlinksInPath().path).sorted() {
            // From configs/ only the profiles: a display ROM there (built in a working copy)
            // would stand where each device's own ROM is copied in.
            guard ["webos", "configs/versions.json"].contains(relative)
                    || ["scripts/", "guest/"].contains(where: { relative.hasPrefix($0) }) else { continue }
            let input = runtime.appendingPathComponent(relative)
            guard (try fm.attributesOfItem(atPath: input.path))[.type] as? FileAttributeType == .typeRegular else { continue }
            let data = try Data(contentsOf: input)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            manifest[relative] = digest
            let target = destination.appendingPathComponent(relative)
            let existing = try? Data(contentsOf: target)
            if existing != data {
                try privateDirectory(target.deletingLastPathComponent())
                try data.write(to: target, options: .atomic)
                let mode = (try fm.attributesOfItem(atPath: input.path))[.posixPermissions] ?? 0o600
                try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path)
            }
        }
        guard manifest["webos"] != nil, manifest["configs/versions.json"] != nil else {
            throw RuntimeError(message: "This application's runtime resources are incomplete. Reinstall the complete .app bundle.")
        }
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(to: destination.appendingPathComponent("runtime-manifest.json"), options: .atomic)
        for item in ["images/original", "images/work", "state", "logs"] {
            try privateDirectory(destination.appendingPathComponent(item))
        }
    }
    // MARK: - Devices

    package func privateDirectory(_ path: URL) throws { try store.privateDirectory(path) }
    package func location(_ id: UUID) -> URL { store.location(id) }
    package func records() throws -> [DeviceRecord] { try store.records() }
    package func save(_ record: DeviceRecord) throws { try store.save(record) }
    package func storage(_ device: DeviceRecord) -> Int64 { store.storage(device) }
    @discardableResult package func command(_ name: String, _ arguments: [String], environment: [String: String] = [:], output: ((String) -> Void)? = nil) throws -> String {
        try RuntimeDependencies.requireIntact()
        return try store.command(name, arguments, environment: environment, output: output)
    }
    package func paths(_ device: DeviceRecord) throws -> ProjectPaths {
        try ConfigLoader.paths(root: location(device.id), version: device.version)
    }
    private func requireStopped(_ device: DeviceRecord) throws {
        try RuntimeDependencies.requireIntact()
        try store.requireStopped(device) {
            let p = try paths(device)
            return [p.disk, p.devDisk]
        }
    }
    package func create(name: String, version: String) throws -> DeviceRecord {
        try store.beginMutation(); defer { store.endMutation() }
        let device = newRecord(name: name, version: version)
        try store.publish(try stage(device), as: device)
        return device
    }
    private func newRecord(name: String, version: String) -> DeviceRecord {
        DeviceRecord(id: UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "webOS \(version)" : name,
                     version: version, created: Date(), lastUsed: nil)
    }
    /// Stages a device that overlays this version's templates; `fill` copies any
    /// further data into it before it can appear.
    private func stage(_ record: DeviceRecord, fill: (ProjectPaths, URL) throws -> Void = { _, _ in }) throws -> URL {
        let version = record.version
        let source = try ConfigLoader.paths(root: sources, version: version)
        guard fileExists(source.devDisk), fileExists(source.bootISO), fileExists(source.vgaROM) else {
            throw RuntimeError(message: "Set up webOS \(version) first. A complete compatibility template, boot ISO and display ROM are required.")
        }
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: source.devDisk.path)
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: source.base.path)
        return try store.stage(record) { work in
            try installRuntime(at: work)
            let p = try ConfigLoader.paths(root: work, version: version)
            for version in try ConfigLoader.load(root: sources).versions.keys {
                let tag = version.replacingOccurrences(of: ".", with: "")
                let original = source.imagesWork.appendingPathComponent("extract-\(tag)")
                if fileExists(original) {
                    try fm.createSymbolicLink(at: p.imagesWork.appendingPathComponent("extract-\(tag)"), withDestinationURL: original)
                }
            }
            try fm.createSymbolicLink(at: p.base, withDestinationURL: source.base)
            let romDirectory = p.vgaROM.deletingLastPathComponent()
            try privateDirectory(romDirectory)
            // The new device folder is this operation's own: anything at the ROM's place is replaced.
            if (try? fm.attributesOfItem(atPath: p.vgaROM.path)) != nil { try fm.removeItem(at: p.vgaROM) }
            try fm.copyItem(at: source.vgaROM, to: p.vgaROM)
            try command("qemu-img", ["create", "-f", "qcow2", "-F", "qcow2", "-b", source.devDisk.path, p.devDisk.path])
            try command("qemu-img", ["create", "-f", "qcow2", "-F", "qcow2", "-b", source.base.path, p.disk.path])
            try Data().write(to: URL(fileURLWithPath: p.devDisk.path + ".buildstamp"))
            try fill(p, work)
            return [p.devDisk, p.disk]
        }
    }
    package func duplicate(_ device: DeviceRecord, name: String) throws -> DeviceRecord {
        try store.beginMutation(); defer { store.endMutation() }
        let executionLease = try store.executionLease(); defer { withExtendedLifetime(executionLease) {} }
        try requireStopped(device)
        let old = try paths(device)
        let copy = newRecord(name: name, version: device.version)
        let work = try stage(copy) { new, _ in
            try store.copyDisk(old.devDisk, over: new.devDisk)
            try store.copyDisk(old.disk, over: new.disk)
        }
        try store.publish(work, as: copy)
        return copy
    }
    // Removal and reset retain a private recovery copy, never shared source data.
    package func remove(_ device: DeviceRecord) throws {
        try store.beginMutation(); defer { store.endMutation() }
        let executionLease = try store.executionLease(); defer { withExtendedLifetime(executionLease) {} }
        try requireStopped(device)
        try store.remove(device)
    }
    package func reset(_ device: DeviceRecord) throws {
        try store.beginMutation(); defer { store.endMutation() }
        let executionLease = try store.executionLease(); defer { withExtendedLifetime(executionLease) {} }
        try requireStopped(device)
        try store.replace(device) {
            try stage(DeviceRecord(id: device.id, name: device.name, version: device.version, created: device.created, lastUsed: nil))
        }
    }

    // MARK: - Templates

    /// How an archive reached the app, as its provenance record says it.
    package enum ArchiveSource: String {
        /// Fetched from the profile's link by the app's own downloader in this run.
        case downloaded
        /// A file already in the images folder, kept by an earlier download or import.
        case existing = "existing file"
        /// Chosen by the person with Import SDK Archive….
        case imported = "manual import"
    }

    /// What is written beside a prepared template: where its archive came from.
    package static func provenance(version: String, sha256: String, source: ArchiveSource, profileURL: String?) -> [String: Any] {
        var record: [String: Any] = ["kind": "verified-sdk-archive", "version": version, "sha256": sha256, "preparedAt": ISO8601DateFormatter().string(from: Date())]
        record["acquired"] = source.rawValue
        if source == .downloaded, let address = profileURL {
            record["host"] = URL(string: address)?.host ?? ""
            record["profileURL"] = address
        } else {
            record["profileURL"] = source == .imported ? "manual import" : "not recorded"
        }
        return record
    }

    package func prepareArchive(_ archive: URL, version: String, source: ArchiveSource = .imported) throws {
        try store.beginMutation(); defer { store.endMutation() }
        let p = try ConfigLoader.paths(root: sources, version: version)
        let cfg = p.profile
        let handle = try FileHandle(forReadingFrom: archive); defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == cfg.ova_sha256 else { throw RuntimeError(message: "Archive checksum mismatch. Expected \(cfg.ova_sha256), received \(digest). The archive was not extracted.") }
        if archive.standardizedFileURL != p.ova.standardizedFileURL {
            if fileExists(p.ova) {
                let existing = try FileHandle(forReadingFrom: p.ova); defer { try? existing.close() }
                var previous = SHA256()
                while let data = try existing.read(upToCount: 1 << 20), !data.isEmpty { previous.update(data: data) }
                if previous.finalize().map({ String(format: "%02x", $0) }).joined() != cfg.ova_sha256 {
                    try fm.moveItem(at: p.ova, to: URL(fileURLWithPath: p.ova.path + ".rejected-" + UUID().uuidString))
                }
            }
            if !fileExists(p.ova) { try store.installCopy(archive, at: p.ova) }
        }
        if version == "1.4.5", !fileExists(p.bootISO) { throw RuntimeError(message: "1.4.5 archive verified and saved. Set up 2.2.4 first to provide the original SDK boot ISO, then select 1.4.5 and import the same archive again.") }
        try command("python3", [sources.appendingPathComponent("webos").path, "setup", version])
        if !fileExists(p.devDisk) {
            try command("/bin/bash", [sources.appendingPathComponent("scripts/make-devshell-image.sh").path, p.devDisk.path], environment: ["WEBOS_VERSION": version])
            try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: p.devDisk.path)
        }
        let provenance = Self.provenance(version: version, sha256: digest, source: source, profileURL: cfg.ova_url)
        try JSONSerialization.data(withJSONObject: provenance, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: p.devDisk.path + ".provenance.json"), options: .atomic)
    }

    package func migrate(from original: URL) throws -> Int {
        try store.beginMutation(); defer { store.endMutation() }
        let executionLease = try store.executionLease(); defer { withExtendedLifetime(executionLease) {} }
        let config = try ConfigLoader.load(root: original)
        var imported = 0
        for version in config.versions.keys.sorted() {
            let old = try ConfigLoader.paths(root: original, version: version)
            guard fileExists(old.devDisk) || fileExists(old.disk) else { continue }
            if RunningMachine.running(pidFile: old.pidFile) != nil {
                throw RuntimeError(message: "Stop the existing webOS \(version) device before importing it.")
            }
            let shared = try ConfigLoader.paths(root: sources, version: version)
            let fm = FileManager.default
            for pair in [(old.base, shared.base), (old.bootISO.deletingLastPathComponent(), shared.bootISO.deletingLastPathComponent()), (old.vgaROM, shared.vgaROM)] {
                guard fileExists(pair.0) else { throw RuntimeError(message: "Existing profile is incomplete: \(pair.0.path)") }
                if !fileExists(pair.1) {
                    try privateDirectory(pair.1.deletingLastPathComponent())
                    try store.installCopy(pair.0, at: pair.1)
                }
            }
            if !fileExists(shared.devDisk) {
                try command("/bin/bash", [sources.appendingPathComponent("scripts/make-devshell-image.sh").path, shared.devDisk.path], environment: ["WEBOS_VERSION": version])
                try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: shared.devDisk.path)
            }
            let record = newRecord(name: "Imported webOS \(version)", version: version)
            let input = fileExists(old.devDisk) ? old.devDisk : old.disk
            let work = try stage(record) { p, folder in
                try store.copyDisk(input, over: p.devDisk)
                let provenance: [String: Any] = ["kind": "trusted-local-migration", "source": original.path, "version": version, "importedAt": ISO8601DateFormatter().string(from: Date()), "archiveChecksumVerified": false]
                try JSONSerialization.data(withJSONObject: provenance, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("migration-provenance.json"), options: .atomic)
            }
            try store.publish(work, as: record)
            imported += 1
        }
        return imported
    }
}
