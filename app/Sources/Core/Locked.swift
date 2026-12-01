// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A value that more than one thread reads or writes. Each access is atomic; a
/// decision that depends on the value staying put still has to be made on the
/// queue that owns it.
@propertyWrapper
package final class Locked<Value> {
    private let lock = NSLock()
    private var value: Value

    package init(wrappedValue: Value) { value = wrappedValue }

    package var wrappedValue: Value {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); defer { lock.unlock() }; value = newValue }
    }
}
