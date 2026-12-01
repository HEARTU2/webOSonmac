// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
// Self-tests for the webOS device code, kept out of the app. See tests/README.md.
//
//   webos-selftest --runtime-self-test
//   webos-selftest [--device ID] --self-test [VERSION] [--screenshot FILE]
//                  [--resume NAME] [--quick-resume-cycle]
import AppKit
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

// Use the tool folders chosen in the app, without copying or changing its settings.
if let chosen = UserDefaults.standard.persistentDomain(forName: "io.github.heartu2.webosonmac") {
    UserDefaults.standard.register(defaults: chosen.filter { ["DependencyDirectory", "FirmwareDirectory"].contains($0.key) })
}

// MARK: - Self test

final class SelfTestDelegate: EmulatorDelegate {
    var frames = 0
    var lastSize = CGSize.zero
    var lastFrameBytes: Data?
    var failed = false
    var resumedSeen = false
    func emulator(_ e: Emulator, status: String) {
        if status.contains("resumed from snapshot") { resumedSeen = true }
        print("STATUS \(status)")
    }
    func emulator(_ e: Emulator, log: String) { print("LOG \(log)", terminator: log.hasSuffix("\n") ? "" : "\n") }
    func emulator(_ e: Emulator, frame: CGImage, width: Int, height: Int) {
        frames += 1
        lastSize = CGSize(width: width, height: height)
        lastFrameBytes = frame.dataProvider?.data as Data?
    }
    func emulator(_ e: Emulator, failed: String) { self.failed = true; print("FAIL \(failed)") }
    func emulator(_ e: Emulator, bootedIn seconds: Double) { print(String(format: "BOOTED %.1f", seconds)) }
}

func pumpRunLoop(_ seconds: Double) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
}

func runSelfTest(version: String, screenshot: String?, resume: String? = nil,
                 quickCycle: Bool = false) -> Int32 {
    let root = resolveRoot()
    print("root: \(root.path)")
    let delegate = SelfTestDelegate()
    let emulator: Emulator
    do {
        emulator = try Emulator.forSelfTest(root: root, version: version)
    } catch {
        print("FAIL \(error.localizedDescription)")
        return 2
    }
    emulator.delegate = delegate
    if let resume {
        print("resuming snapshot: \(resume)")
        emulator.start(resume: resume)
    } else {
        emulator.start()
    }
    let deadline = Date().addingTimeInterval(200)
    while Date() < deadline && !emulator.booted && !delegate.failed {
        pumpRunLoop(0.2)
    }
    // let Luna finish painting the launcher, and wait for the dev input socket
    pumpRunLoop(3.0)
    let touchDeadline = Date().addingTimeInterval(90)
    while Date() < touchDeadline && !emulator.touchReady && !delegate.failed {
        pumpRunLoop(0.25)
    }
    // "Booted" can be reported while the splash is still showing, so wait for the
    // home screen before judging input or saving state.
    var detector = HomeScreenDetector()
    var atHomeScreen = false
    let homeDeadline = Date().addingTimeInterval(120)
    while emulator.booted && !atHomeScreen && !delegate.failed && Date() < homeDeadline {
        pumpRunLoop(HomeScreenDetector.sampleInterval)
        atHomeScreen = detector.add(emulator.contentRatio)
    }
    let booted = emulator.booted
    var acceptance = booted && atHomeScreen && emulator.touchReady && !delegate.failed
    if booted && !atHomeScreen { print("FAIL the home screen did not appear") }
    print("booted=\(booted) frames=\(delegate.frames) size=\(Int(delegate.lastSize.width))x\(Int(delegate.lastSize.height)) touch=\(emulator.touchReady) content=\(String(format: "%.4f", emulator.contentRatio))")
    if booted && emulator.touchReady {
        // Launcher dock position scales with the guest profile (320x480,
        // 480x800 and 1024x768), so do not hard-code the phone coordinates.
        let w = Int(emulator.frameSize.width)
        let h = Int(emulator.frameSize.height)
        let beforeInput = delegate.lastFrameBytes
        let x = version == "3.0.5" ? Int(Double(w) * 0.95) : Int(Double(w) * 0.89)
        let y = version == "1.4.5" ? 418 : Int(Double(h) * 0.93)
        emulator.touchDown(x: x, y: y)
        pumpRunLoop(0.15)
        emulator.touchUp()
        pumpRunLoop(1.5)
        if let beforeInput, let afterInput = delegate.lastFrameBytes, beforeInput.count == afterInput.count, !beforeInput.isEmpty {
            var changed = 0
            for offset in stride(from: 0, to: beforeInput.count, by: 4) where beforeInput[offset] != afterInput[offset] { changed += 1 }
            let ratio = Double(changed) / Double(max(1, beforeInput.count / 4))
            print(String(format: "INPUT_FRAME_CHANGED %.4f", ratio))
            if ratio < 0.01 { acceptance = false; print("FAIL no meaningful display response to input; inspect screenshot and live GUI") }
        } else { acceptance = false; print("FAIL missing comparable frames for input check") }
    }
    if let path = screenshot, booted {
        do {
            try emulator.screenshot(to: URL(fileURLWithPath: path))
            print("SCREENSHOT \(path)")
        } catch {
            acceptance = false
            print("FAIL screenshot: \(error.localizedDescription)")
        }
    }
    if quickCycle && booted {
        print("QUICK_CYCLE save")
        var saved = false
        var saveError: String?
        emulator.saveQuickState { result in
            switch result {
            case .success: saved = true
            case .failure(let e): saveError = e.localizedDescription
            }
        }
        let saveDeadline = Date().addingTimeInterval(60)
        while !saved && saveError == nil && Date() < saveDeadline { pumpRunLoop(0.2) }
        if let saveError {
            acceptance = false
            print("FAIL quick save: \(saveError)")
        } else if saved {
            print("QUICK_CYCLE resume")
            delegate.resumedSeen = false
            emulator.quickResume()
            let deadline2 = Date().addingTimeInterval(60)
            while !delegate.resumedSeen && !delegate.failed && Date() < deadline2 {
                pumpRunLoop(0.2)
            }
            print("QUICK_RESUME_OK \(delegate.resumedSeen) frames=\(delegate.frames)")
            acceptance = acceptance && delegate.resumedSeen && !delegate.failed
        } else { acceptance = false; print("FAIL quick save timed out") }
    }
    emulator.stop()
    var waited = 0.0
    while emulator.running && waited < 15 {
        pumpRunLoop(0.2); waited += 0.2
    }
    print("stopped=\(!emulator.running)")
    return acceptance && !emulator.running && !delegate.failed ? 0 : 1
}

// MARK: - Entry point

let args = CommandLine.arguments
if args.contains("--runtime-self-test") { exit(runRuntimeSelfTest()) }
if let i = args.firstIndex(of: "--self-test") {
    let version = (i + 1 < args.count && !args[i + 1].hasPrefix("--")) ? args[i + 1] : "2.2.4"
    var shot: String? = nil
    if let j = args.firstIndex(of: "--screenshot"), j + 1 < args.count { shot = args[j + 1] }
    var resume: String? = nil
    if let j = args.firstIndex(of: "--resume"), j + 1 < args.count { resume = args[j + 1] }
    exit(runSelfTest(version: version, screenshot: shot, resume: resume,
                     quickCycle: args.contains("--quick-resume-cycle")))
}
FileHandle.standardError.write(Data("usage: webos-selftest --runtime-self-test | [--device ID] --self-test [VERSION]\n".utf8))
exit(2)
