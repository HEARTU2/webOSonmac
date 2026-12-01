// swift-tools-version:5.9
// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
// Builds the same sources as scripts/build-app.sh, split into modules so that the
// compiler enforces the direction of dependencies. The script remains the way the
// app bundle is made.
import PackageDescription

let package = Package(
    name: "webos",
    platforms: [.macOS(.v13)],
    targets: [
        // Shared by any emulated platform: nothing here knows about webOS.
        .target(name: "EmulatorCore", path: "app/Sources/Core"),
        // Everything specific to webOS guests.
        .target(name: "WebOSDevice", dependencies: ["EmulatorCore"], path: "app/Sources/WebOS"),
        // Self-tests, built from the same modules as the app.
        .executableTarget(name: "webos-selftest", dependencies: ["EmulatorCore", "WebOSDevice"],
                          path: "tests/SelfTest"),
        // The macOS interface.
        .executableTarget(name: "WebOSEmulator", dependencies: ["EmulatorCore", "WebOSDevice"],
                          path: "app/Sources/App"),
    ],
    swiftLanguageVersions: [.v5]
)
