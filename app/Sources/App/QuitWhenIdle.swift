// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

/// Runs `then` once `isPending` becomes false, checking twice a second.
///
/// This uses a run loop timer on purpose. `then` usually quits the app, and while
/// a device is running AppKit waits inside that call for an answer sent through
/// the main dispatch queue. Called from a block on that same queue, the answer
/// could never be delivered and the app would hang.
func whenIdle(_ isPending: @escaping () -> Bool, then: @escaping () -> Void) {
    Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { timer in
        if isPending() { return }
        timer.invalidate()
        then()
    }
}
