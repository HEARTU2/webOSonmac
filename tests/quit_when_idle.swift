// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Cocoa

/// Quits the way the app does while a device is running: the delegate asks AppKit
/// to wait and answers later from the main dispatch queue.
final class SlowQuitDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        var checks = 0
        whenIdle({ checks += 1; return checks < 3 }) { NSApp.terminate(nil) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        DispatchQueue.global().async {
            DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        print("PASS quitting after waiting completes when the app must answer later")
        fflush(stdout)
    }
}

@main
struct QuitWhenIdleTest {
    static func main() {
        // Runs off the main thread, so it still fires if the quit deadlocks.
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
            print("FAIL the app never finished quitting after waiting")
            fflush(stdout)
            exit(1)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let delegate = SlowQuitDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
