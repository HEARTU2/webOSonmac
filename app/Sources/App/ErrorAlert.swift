// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// The alert the app shows when something goes wrong. It says what happened and
/// what to do, and Copy Details puts the whole message and the app's version on
/// the clipboard, to send to whoever is helping.
enum ErrorAlert {
    static var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? "development build"
    }

    /// Parts of a message that already tell the person what to do.
    private static let alreadyAdvises = ["Reinstall the app", "Press Start", "first.", "Wait for", "Stop the", "Free at least", "Choose ", "Retry", "Import "]

    /// What to do, unless the message already says it.
    static func advice(for message: String) -> String? {
        if alreadyAdvises.contains(where: { message.contains($0) }) { return nil }
        return "What to do: close this message and try again. If it happens again, choose Copy Details and send it to whoever is helping you."
    }

    /// Everything a helper needs: the full message and the version of the app.
    static func details(_ message: String, version: String = appVersion) -> String {
        "Classic webOS \(version)\n\n\(message)"
    }

    static func make(_ message: String, version: String = appVersion) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "That did not work"
        alert.informativeText = [message, advice(for: message)].compactMap { $0 }.joined(separator: "\n\n")
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Copy Details")
        alert.buttons[1].setAccessibilityLabel("Copy Details: copies the message and the app version to the clipboard")
        return alert
    }

    /// Does what the chosen button says. OK does nothing; Copy Details copies.
    static func handle(_ response: NSApplication.ModalResponse, message: String, version: String = appVersion,
                       pasteboard: NSPasteboard = .general) {
        guard response == .alertSecondButtonReturn else { return }
        copy(details(message, version: version), to: pasteboard)
    }

    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
