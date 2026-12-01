// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if SWIFT_PACKAGE
import EmulatorCore
#endif

/// When the app may call a guest ready, from one sample of the display a second.
///
/// The boot splash is almost dark but pulses past a faint mark, so a cold boot
/// must stay mostly painted for a few samples once the boot floor has passed. A
/// display that stays dim is still accepted after a long wait.
package struct ReadinessRule {
    package static let dimDisplayWait: TimeInterval = 150
    private let bootFloor: TimeInterval
    private var steadySamples = 0

    package init(bootFloor: TimeInterval = 35) { self.bootFloor = bootFloor }

    package mutating func add(paintedShare: Double, elapsed: TimeInterval, resumed: Bool) -> Bool {
        // A restored snapshot has no splash to wait out.
        if resumed { return paintedShare > 0.08 }
        guard elapsed > bootFloor else { return false }
        steadySamples = paintedShare >= 0.5 ? steadySamples + 1 : 0
        return steadySamples >= 3 || (elapsed >= Self.dimDisplayWait && paintedShare > 0.08)
    }
}

/// Tells the guest's home screen from its boot splash, for the self-test.
///
/// The splash is almost entirely dark but pulses, and a single bright moment can
/// pass the app's readiness mark. A home screen is mostly painted and stays so.
package struct HomeScreenDetector {
    package static let sampleInterval = 0.25
    package init() {}
    private var steadySamples = 0

    /// Add one sample of the painted share of the display. True once it has stayed
    /// mostly painted for three seconds.
    package mutating func add(_ paintedShare: Double) -> Bool {
        steadySamples = paintedShare >= 0.5 ? steadySamples + 1 : 0
        return steadySamples >= 12
    }
}
