// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit
#if SWIFT_PACKAGE
import EmulatorCore
#endif

// MARK: - Configuration

package struct ScreenInfo: Decodable {
    package let width: Int
    package let height: Int
    package let orientation: String?
}

package struct QemuInfo: Decodable {
    package let machine: String
    package let cpu: String
    package let memory_mb: Int
    package let smp: Int
    package let vga_rom: String
    package let vgamem_mb: Int?
    package let audio: String
    package let nic: String
    package let boot_order: String
    package let usb_tablet: Bool?
}

package struct VersionProfile: Decodable {
    package let display_name: String
    package let family: String
    package let ova_url: String?
    package let ova_filename: String
    package let ova_sha256: String
    package let vmdk: String
    package let boot_iso: String
    package let boot_iso_version: String?
    package let screen: ScreenInfo
    package let qemu: QemuInfo
    package let port_forwards: [String: Int]
    /// The ports of `port_forwards` that reach the guest's SSH server, and the rest
    /// (Luna bus, debugger, inspector, HTTP): those are developer services, offered apart.
    package var sshForwards: [String: Int] { port_forwards.filter { $0.value == 22 } }
    package var debugForwards: [String: Int] { port_forwards.filter { $0.value != 22 } }
}

package struct VersionConfig: Decodable {
    package let schema: Int
    package let versions: [String: VersionProfile]
}

package struct ProjectPaths {
    /// One webOS device runs at a time.
    static let busyMessage = "Another classic webOS device is running. Stop it before starting this device."

    package let root: URL
    package let version: String
    package let profile: VersionProfile

    package var tag: String { version.replacingOccurrences(of: ".", with: "") }
    package var imagesOriginal: URL { root.appendingPathComponent("images/original") }
    package var imagesWork: URL { root.appendingPathComponent("images/work") }
    package var state: URL { root.appendingPathComponent("state") }
    package var logs: URL { root.appendingPathComponent("logs") }

    package var ova: URL { imagesOriginal.appendingPathComponent(profile.ova_filename) }
    package var extract: URL { imagesWork.appendingPathComponent("extract-\(tag)") }
    package var base: URL { imagesWork.appendingPathComponent("webos\(tag)-base.qcow2") }
    package var disk: URL { imagesWork.appendingPathComponent("webos\(tag).qcow2") }
    package var devDisk: URL { imagesWork.appendingPathComponent("webos\(tag)-devshell.qcow2") }
    package var bootISO: URL {
        let sourceTag = (profile.boot_iso_version ?? version).replacingOccurrences(of: ".", with: "")
        return imagesWork.appendingPathComponent("extract-\(sourceTag)").appendingPathComponent(profile.boot_iso)
    }
    package var vgaROM: URL { root.appendingPathComponent(profile.qemu.vga_rom) }
    package var ipcDirectory: URL {
        let digest = SHA256.hash(data: Data(root.standardizedFileURL.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return URL(fileURLWithPath: "/tmp/classic-webos-\(getuid())", isDirectory: true).appendingPathComponent(digest, isDirectory: true)
    }
    package var qmp: URL { ipcDirectory.appendingPathComponent("webos\(tag).qmp") }
    /// Host ends of the guest's touch daemon and developer shell.
    package var touchSocket: URL { ipcDirectory.appendingPathComponent("webos\(tag).touch") }
    package var shellSocket: URL { ipcDirectory.appendingPathComponent("webos\(tag).shell") }
    /// Where a package waits for the guest while it is being installed.
    package var packageSocket: URL { ipcDirectory.appendingPathComponent("webos\(tag).pkg") }
    package var pidFile: URL { state.appendingPathComponent("webos\(tag).pid") }
    package var log: URL { logs.appendingPathComponent("webos\(tag)-app.log") }
}

package enum ConfigLoader {
    package static func load(root: URL) throws -> VersionConfig {
        let url = root.appendingPathComponent("configs/versions.json")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(VersionConfig.self, from: data)
    }

    package static func paths(root: URL, version: String) throws -> ProjectPaths {
        let cfg = try load(root: root)
        guard let p = cfg.versions[version] else {
            throw NSError(domain: "webos", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "unknown version \(version)"])
        }
        return ProjectPaths(root: root, version: version, profile: p)
    }
}
