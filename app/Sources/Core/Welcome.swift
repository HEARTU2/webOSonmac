// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only

/// What a launch should show, decided from what the user has already seen and made.
package enum Welcome: Equatable {
    /// The welcome screen.
    case welcome
    /// A notice offering the tour to someone who already has devices.
    case offerTour
    case nothing

    // Preference keys.
    package static let seenKey = "WelcomeSeen"
    package static let tourOfferedKey = "TourOffered"
    package static let advancedOpenKey = "AdvancedOpen"
    /// Whether the app may look for a newer release when it opens. The update check reads it.
    package static let checkForUpdatesKey = "CheckForUpdates"
    /// The release the person chose not to hear about again (its version, as the notice showed it).
    package static let skippedUpdateKey = "SkippedUpdate"

    /// On unless the person has turned it off.
    package static func checksForUpdates(stored: Bool?) -> Bool { stored ?? true }

    package static func decide(deviceCount: Int, welcomeSeen: Bool, tourOffered: Bool) -> Welcome {
        if welcomeSeen { return .nothing }
        if deviceCount == 0 { return .welcome }
        return tourOffered ? .nothing : .offerTour
    }

    /// Whether the main window's Advanced section starts open: the user's stored
    /// choice, and until there is one, whether the developer shell is already on.
    package static func advancedStartsOpen(stored: Bool?, developerShell: Bool) -> Bool {
        stored ?? developerShell
    }
}
