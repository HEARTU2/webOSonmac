// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// One thing the tour points at. The id ties a stop to a control of the main
/// window; the words are for a beginner and stay short.
struct TourStop: Equatable {
    let id: String
    let title: String
    let text: String

    static let all: [TourStop] = [
        TourStop(id: "device", title: "Your device",
                 text: "Pick which phone or tablet you want to use. Each one keeps its own apps and settings."),
        TourStop(id: "newDevice", title: "New Device",
                 text: "Add another device, for example a different webOS version."),
        TourStop(id: "startStop", title: "Start, Stop and Restart",
                 text: "Start switches the device on. Stop switches it off. Restart does both. The first start takes a minute or two."),
        TourStop(id: "screen", title: "The device screen",
                 text: "This is the device. Click it as you would tap a real screen."),
        TourStop(id: "gestures", title: "Swipes and holds",
                 text: "Drag with the mouse to swipe. Press and hold for a moment to long-press."),
        TourStop(id: "quickState", title: "Quick Save and Resume",
                 text: "Quick Save keeps the device exactly as it is. Quick Resume brings it back in a moment, with your apps still open."),
        TourStop(id: "network", title: "Network",
                 text: "Choose whether the device can reach the internet. The safe default blocks it."),
        TourStop(id: "advanced", title: "Advanced",
                 text: "Tools for developers: a command line, snapshots and the log. You can leave this alone."),
        TourStop(id: "help", title: "Help",
                 text: "Find help here. Help, then Welcome shows where every control is."),
    ]
}
