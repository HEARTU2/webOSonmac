// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only

/// A release number: `X.Y.Z`, optionally with a leading `v` and a `-suffix`.
///
/// Numbers are compared as numbers (0.10.0 is newer than 0.9.0). A version with a
/// suffix ranks below the same version without one (0.2.0-beta.1 is older than 0.2.0).
/// Suffixes compare with each other as semantic versioning says: dot-separated
/// pieces, numbers by value and below text, text letter by letter, and a suffix
/// that is a prefix of another is the older one. Anything that is not a version
/// (`latest`, nothing at all, extra parts, a number too big to count) is not one.
package struct AppVersion: Comparable, Hashable, CustomStringConvertible {
    private let numbers: [Int]
    private let suffix: [String]?
    /// The version as written without a leading `v`.
    package let description: String

    package init?(_ text: String) {
        var rest = Substring(text)
        if rest.first == "v" { rest = rest.dropFirst() }
        let core: Substring, tail: Substring?
        if let dash = rest.firstIndex(of: "-") {
            core = rest[..<dash]; tail = rest[rest.index(after: dash)...]
        } else {
            core = rest; tail = nil
        }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            // Nine digits cannot overflow, and no release will need more.
            guard (1...9).contains(part.utf8.count), part.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let n = Int(part) else { return nil }
            numbers.append(n)
        }
        var suffix: [String]?
        if let tail {
            let pieces = tail.split(separator: ".", omittingEmptySubsequences: false)
            guard !tail.isEmpty, !tail.utf8.contains(where: { !Self.allowed($0) }), !pieces.contains(where: \.isEmpty) else { return nil }
            // As in semantic versioning, a number in the suffix has no leading zero: "01" and "1"
            // would otherwise be neither equal nor one before the other.
            guard !pieces.contains(where: { $0.count > 1 && $0.first == "0" && $0.utf8.allSatisfy { $0 >= 48 && $0 <= 57 } }) else { return nil }
            suffix = pieces.map(String.init)
        }
        self.numbers = numbers
        self.suffix = suffix
        description = String(rest)
    }

    private static func allowed(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 45 || byte == 46
    }

    package static func == (a: AppVersion, b: AppVersion) -> Bool { a.numbers == b.numbers && a.suffix == b.suffix }
    package func hash(into hasher: inout Hasher) { hasher.combine(numbers); hasher.combine(suffix) }

    package static func < (a: AppVersion, b: AppVersion) -> Bool {
        if a.numbers != b.numbers { return a.numbers.lexicographicallyPrecedes(b.numbers) }
        switch (a.suffix, b.suffix) {
        case (nil, _): return false
        case (_?, nil): return true
        case let (x?, y?): return precedes(x, y)
        }
    }

    private static func precedes(_ x: [String], _ y: [String]) -> Bool {
        for (p, q) in zip(x, y) where p != q {
            switch (Int(p), Int(q)) {
            case let (m?, n?): return m < n
            case (_?, nil): return true
            case (nil, _?): return false
            default: return p < q
            }
        }
        return x.count < y.count
    }
}
