// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// One line the image downloader (scripts/image_download.py) prints.
package enum DownloadEvent: Equatable {
    case progress(version: String, bytes: Int64, total: Int64)
    case retry(version: String, attempt: Int)
    case done(version: String, path: String)
    case failed(version: String, code: String, message: String)

    /// The event a line carries, or nil for anything else: blank lines, text that
    /// is not JSON, cut-off JSON, unknown events and events missing a field.
    package static func parse(_ line: String) -> DownloadEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let name = object["event"] as? String, let version = object["version"] as? String else { return nil }
        func whole(_ key: String) -> Int64? {
            guard let number = object[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue == Double(number.int64Value) else { return nil }
            return number.int64Value
        }
        switch name {
        case "progress":
            guard let bytes = whole("bytes"), let total = whole("total") else { return nil }
            return .progress(version: version, bytes: bytes, total: total)
        case "retry":
            guard let attempt = whole("attempt") else { return nil }
            return .retry(version: version, attempt: Int(attempt))
        case "done":
            guard let path = object["path"] as? String else { return nil }
            return .done(version: version, path: path)
        case "error":
            guard let code = object["code"] as? String, let message = object["message"] as? String else { return nil }
            return .failed(version: version, code: code, message: message)
        default:
            return nil
        }
    }
}

/// A download the downloader says is still needed: what the consent notice lists.
package struct PlannedImage: Equatable {
    package let version: String
    package let host: String
    package let size: Int64
    package init(version: String, host: String, size: Int64) {
        self.version = version; self.host = host; self.size = size
    }
}

/// Why a download did not finish.
package struct DownloadFailure: Error, LocalizedError, Equatable {
    package let version: String
    package let code: String
    package let message: String
    package var errorDescription: String? { message }
}

/// The download was cancelled; what was received is kept and resumes next time.
package struct DownloadCancelled: Error, LocalizedError {
    package init() {}
    package var errorDescription: String? { "The download was cancelled. What was received is kept, so a later download carries on from there." }
}

/// The words of the download dialogs, in one place.
package enum DownloadCopy {
    package static let consentTitle = "Download webOS images?"
    package static let rights = "These are proprietary Palm/HP software hosted by third parties. Downloading them gives you no rights to them. Continue only if you are entitled to use them."
    package static let verified = "Each file is checked against its expected SHA-256 before use."
    package static let redirects = "A link may pass you on to the storage servers of the hosts named above."
    package static let deleteConfirm = "Delete downloaded webOS files? Your devices are not affected."
    package static let importAlternative = "You can also choose Import SDK Archive… and use a file you already have."

    /// "229 MB", "1.2 GB": the size as the notice shows it.
    package static func size(_ bytes: Int64) -> String {
        bytes < 1_000_000_000 ? "\(Int((Double(bytes) / 1_000_000).rounded())) MB"
            : String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
    }

    package static func consentLine(_ image: PlannedImage) -> String {
        "webOS \(image.version): \(size(image.size)) from \(image.host)"
    }

    package static func consentText(_ images: [PlannedImage]) -> String {
        (images.map(consentLine) + ["", rights, redirects, verified]).joined(separator: "\n")
    }

    /// What the progress line says.
    package static func progressText(_ event: DownloadEvent, position: Int, count: Int) -> String? {
        guard case let .progress(version, bytes, total) = event else { return nil }
        let which = count > 1 ? "Image \(position) of \(count), " : ""
        return "\(which)webOS \(version): \(size(bytes)) of \(size(total))"
    }
}

/// What one click on Download Images… does, worked out from the downloader's own plan
/// so that the notice and the fetches cannot disagree.
package struct DownloadSteps: Equatable {
    /// Every version to set up, in order: its boot-image source first.
    package let order: [String]
    /// The versions to fetch: exactly the ones the notice lists, nothing else.
    package let fetch: Set<String>

    /// `planned` is what the downloader said is still missing. `dependency` is the
    /// version whose boot image `version` needs, and `dependencyNeedsPreparing` says
    /// that image is not yet ready: its archive may already be here, in which case it
    /// is prepared without being fetched.
    package static func make(version: String, dependency: String?, dependencyNeedsPreparing: Bool,
                             planned: [PlannedImage]) -> DownloadSteps {
        var order = planned.map(\.version)
        if let dependency, dependency != version, dependencyNeedsPreparing, !order.contains(dependency) { order.insert(dependency, at: 0) }
        if !order.contains(version) { order.append(version) }
        return DownloadSteps(order: order, fetch: Set(planned.map(\.version)))
    }
}
