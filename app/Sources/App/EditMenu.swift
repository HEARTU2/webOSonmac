// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

/// The standard editing commands. They have no target, so they act on whichever
/// field has keyboard focus. The guest display does not handle them, and Command
/// shortcuts are never sent to the guest.
func makeEditMenuItem() -> NSMenuItem {
    let menu = NSMenu(title: "Edit")
    func add(_ title: String, _ action: String, _ key: String) {
        menu.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
    }
    add("Undo", "undo:", "z")
    add("Redo", "redo:", "Z")
    menu.addItem(.separator())
    add("Cut", "cut:", "x")
    add("Copy", "copy:", "c")
    add("Paste", "paste:", "v")
    add("Delete", "delete:", "")
    add("Select All", "selectAll:", "a")
    let item = NSMenuItem()
    item.submenu = menu
    return item
}
