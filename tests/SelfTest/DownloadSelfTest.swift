// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import AppKit
#if SWIFT_PACKAGE
import EmulatorCore
import WebOSDevice
#endif

/// A stand-in for scripts/image_download.py. It prints what the real one prints and
/// reads what to do from `stub.json` in the root, so nothing here uses a network.
private let stubScript = """
import json, os, signal, sys, time
args = sys.argv[1:]
command = args[0]
root = args[args.index("--root") + 1]
version = args[1] if command in ("plan", "fetch") else ""
settings = json.load(open(os.path.join(root, "stub.json")))
mode = settings.get(version, "ok")
def emit(**event):
    sys.stdout.write(json.dumps(event) + "\\n"); sys.stdout.flush()
with open(os.path.join(root, "stub-calls.log"), "a") as log:
    log.write(command + " " + version + "\\n")
if command == "plan":
    print(json.dumps(settings.get("plan", []))); sys.exit(0)
with open(os.path.join(root, "stub-env-" + (version or command) + ".json"), "w") as out:
    json.dump(dict(os.environ), out)
with open(os.path.join(root, "stub-" + (version or command) + ".pid"), "w") as out:
    out.write(str(os.getpid()))
if command == "clear":
    print(json.dumps([])); sys.exit(0)
def terminated(*_):
    open(os.path.join(root, "stub-" + version + ".terminated"), "w").close()
    sys.exit(143)
signal.signal(signal.SIGTERM, terminated)
emit(event="progress", version=version, bytes=0, total=100)
if mode == "noise":
    print("not json at all"); print('{"event":"progress","version":"' + version + '","bytes":5'); print(json.dumps({"event":"unknown","version":version})); print("")
    sys.stdout.flush()
if mode in ("ok", "noise"):
    emit(event="retry", version=version, attempt=2)
    emit(event="progress", version=version, bytes=100, total=100)
    emit(event="done", version=version, path=os.path.join(root, "images", "original", version + ".bin"))
    sys.exit(0)
if mode == "fail":
    emit(event="error", version=version, code="unavailable", message="The link is not available (HTTP 404). Nothing was installed.")
    sys.exit(1)
if mode == "silent":
    sys.stderr.write("something broke inside\\n"); sys.exit(3)
for _ in range(600):
    time.sleep(0.1)
"""

/// The downloader the app drives, run against a stub: order, cancelling, quitting,
/// failures and the clean environment. No network, no real image.
func runDownloadChecks(library: DeviceLibrary, fixture: URL, check: (String, @autoclosure () throws -> Bool) throws -> Void) throws {
    let fm = FileManager.default
    let root = fixture.appendingPathComponent("download root \(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let script = fixture.appendingPathComponent("stub_image_download.py")
    try Data(stubScript.utf8).write(to: script)
    let queue = DispatchQueue(label: "download-self-test")
    func downloader() -> ImageDownloader { ImageDownloader(sources: root, script: script, callbacks: queue) }
    func configure(_ modes: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: modes).write(to: root.appendingPathComponent("stub.json"))
        try? fm.removeItem(at: root.appendingPathComponent("stub-calls.log"))
    }
    func calls() -> [String] { ((try? String(contentsOf: root.appendingPathComponent("stub-calls.log"))) ?? "").split(separator: "\n").map(String.init) }
    func pid(_ version: String) -> pid_t? {
        (try? String(contentsOf: root.appendingPathComponent("stub-\(version).pid"))).flatMap { pid_t($0) }
    }
    func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }
    func waitUntil(_ seconds: Double, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !condition() && Date() < end { Thread.sleep(forTimeInterval: 0.05) }
        return condition()
    }
    final class Outcome { var events: [DownloadEvent] = []; var result: Result<Void, Error>?; var prepared: [String] = [] }
    /// Starts a download; `during` runs once the first event has arrived.
    func download(_ versions: [String], prepare: ((String) throws -> Void)? = nil, during: ((ImageDownloader) -> Void)? = nil) -> (Outcome, ImageDownloader, DispatchSemaphore) {
        let outcome = Outcome(), finished = DispatchSemaphore(value: 0), d = downloader()
        var first = true
        d.start(versions, event: { event in
            outcome.events.append(event)
            if first { first = false; during?(d) }
        }, prepare: prepare, finished: { result in outcome.result = result; finished.signal() })
        return (outcome, d, finished)
    }
    let allowed = DispatchTimeInterval.seconds(30)

    // Events arrive in the order the script printed them; anything else is ignored.
    try configure(["2.2.4": "noise"])
    var (outcome, _, finished) = download(["2.2.4"])
    try check("downloader: waits for the script and reports success", finished.wait(timeout: .now() + allowed) == .success && { if case .success = outcome.result! { return true } else { return false } }())
    try check("downloader: events come in the printed order, noise ignored",
              outcome.events == [.progress(version: "2.2.4", bytes: 0, total: 100), .retry(version: "2.2.4", attempt: 2),
                                 .progress(version: "2.2.4", bytes: 100, total: 100), .done(version: "2.2.4", path: root.path + "/images/original/2.2.4.bin")])

    // Failure with the script's own message.
    try configure(["2.2.4": "fail"])
    (outcome, _, finished) = download(["2.2.4"])
    _ = finished.wait(timeout: .now() + allowed)
    var failure: DownloadFailure?
    if case .failure(let error)? = outcome.result { failure = error as? DownloadFailure }
    try check("downloader: an error line becomes a failure carrying its code and message",
              failure == DownloadFailure(version: "2.2.4", code: "unavailable", message: "The link is not available (HTTP 404). Nothing was installed."))

    // Non-zero exit without an error line still reports failure.
    try configure(["2.2.4": "silent"])
    (outcome, _, finished) = download(["2.2.4"])
    _ = finished.wait(timeout: .now() + allowed)
    failure = nil
    if case .failure(let error)? = outcome.result { failure = error as? DownloadFailure }
    try check("downloader: an exit without an error line still reports failure, with the exit code and what it said",
              failure?.code == "network" && failure?.message.contains("exit 3") == true && failure?.message.contains("something broke inside") == true
              && outcome.events.contains { if case .failed = $0 { return true } else { return false } })

    // Cancelling ends the child and leaves nothing running.
    try configure(["2.2.4": "slow"])
    let started = DispatchSemaphore(value: 0)
    (outcome, _, finished) = download(["2.2.4"], during: { d in started.signal(); d.cancel() })
    _ = started.wait(timeout: .now() + allowed)
    let ended = finished.wait(timeout: .now() + allowed) == .success
    var cancelled = false
    if case .failure(let error)? = outcome.result { cancelled = error is DownloadCancelled }
    let cancelledPid = pid("2.2.4")
    try check("downloader: cancel() ends the child with SIGTERM and reports a cancellation",
              ended && cancelled && cancelledPid != nil && waitUntil(5) { !alive(cancelledPid!) }
              && fileExists(root.appendingPathComponent("stub-2.2.4.terminated")))
    try? fm.removeItem(at: root.appendingPathComponent("stub-2.2.4.terminated"))

    // Quitting does the same.
    (outcome, _, finished) = download(["2.2.4"], during: { _ in started.signal(); ImageDownloader.stopAll() })
    _ = started.wait(timeout: .now() + allowed)
    let quitEnded = finished.wait(timeout: .now() + allowed) == .success
    let quitPid = pid("2.2.4")
    try check("downloader: quitting ends the child with SIGTERM and leaves no process",
              quitEnded && quitPid != nil && waitUntil(5) { !alive(quitPid!) } && fileExists(root.appendingPathComponent("stub-2.2.4.terminated")))
    try? fm.removeItem(at: root.appendingPathComponent("stub-2.2.4.terminated"))

    // A second start while one runs is refused.
    try configure(["2.2.4": "slow"])
    let busy = downloader()
    let first = DispatchSemaphore(value: 0), second = DispatchSemaphore(value: 0)
    var refused = false
    busy.start(["2.2.4"], event: { _ in first.signal() }, finished: { _ in second.signal() })
    _ = first.wait(timeout: .now() + allowed)
    busy.start(["2.2.4"], event: { _ in }, finished: { result in if case .failure = result { refused = true } })
    busy.cancel(); _ = second.wait(timeout: .now() + allowed)
    try check("downloader: a second download cannot start while one runs", refused && waitUntil(5) { !busy.isRunning })

    // 1.4.5 with nothing present: 2.2.4 is fetched and prepared before 1.4.5.
    try configure([:])
    let order = Locked<[String]>(wrappedValue: [])
    (outcome, _, finished) = download(["2.2.4", "1.4.5"], prepare: { v in order.wrappedValue.append("prepare " + v) })
    _ = finished.wait(timeout: .now() + allowed)
    let doneOrder = outcome.events.compactMap { event -> String? in if case let .done(v, _) = event { return "done " + v } else { return nil } }
    try check("downloader: 2.2.4 is fetched, then prepared, before 1.4.5 is fetched",
              calls() == ["fetch 2.2.4", "fetch 1.4.5"] && order.wrappedValue == ["prepare 2.2.4", "prepare 1.4.5"] && doneOrder == ["done 2.2.4", "done 1.4.5"])

    // Only the versions the notice lists are fetched; the others are just prepared.
    try configure([:])
    order.wrappedValue = []
    let onlySecond = DispatchSemaphore(value: 0)
    let limited = downloader()
    limited.start(["2.2.4", "1.4.5"], fetching: ["1.4.5"], event: { _ in }, prepare: { v in order.wrappedValue.append("prepare " + v) }, finished: { _ in onlySecond.signal() })
    _ = onlySecond.wait(timeout: .now() + allowed)
    try check("downloader: a version outside the fetch list is prepared without being fetched",
              calls() == ["fetch 1.4.5"] && order.wrappedValue == ["prepare 2.2.4", "prepare 1.4.5"])

    // A failed second download keeps the first one prepared.
    try configure(["1.4.5": "fail"])
    order.wrappedValue = []
    (outcome, _, finished) = download(["2.2.4", "1.4.5"], prepare: { v in order.wrappedValue.append("prepare " + v) })
    _ = finished.wait(timeout: .now() + allowed)
    failure = nil
    if case .failure(let error)? = outcome.result { failure = error as? DownloadFailure }
    try check("downloader: a failed second download keeps the first prepared and reports the second",
              order.wrappedValue == ["prepare 2.2.4"] && failure?.version == "1.4.5")

    // A preparation that fails stops the rest.
    try configure([:])
    (outcome, _, finished) = download(["2.2.4", "1.4.5"], prepare: { _ in throw RuntimeError(message: "prepare broke") })
    _ = finished.wait(timeout: .now() + allowed)
    var prepareMessage = ""
    if case .failure(let error)? = outcome.result { prepareMessage = error.localizedDescription }
    try check("downloader: a failed preparation stops before the next download", calls() == ["fetch 2.2.4"] && prepareMessage == "prepare broke")

    // Cancelling while the last image is prepared (Cancel Download and Quit) still reports a
    // cancellation, so that the guided path does not go on to create and start a device.
    try configure([:])
    let lastPrepare = downloader()
    let lastDone = DispatchSemaphore(value: 0)
    let lastResult = Locked<Result<Void, Error>?>(wrappedValue: nil)
    lastPrepare.start(["2.2.4"], event: { _ in }, prepare: { _ in lastPrepare.cancel() },
                      finished: { result in lastResult.wrappedValue = result; lastDone.signal() })
    _ = lastDone.wait(timeout: .now() + allowed)
    var lastCancelled = false
    if case .failure(let error)? = lastResult.wrappedValue { lastCancelled = error is DownloadCancelled }
    try check("downloader: a cancel during the last preparation is reported as a cancellation, not success", lastCancelled)

    // The script runs in the clean environment the app gives every tool.
    try configure([:])
    setenv("PYTHONPATH", "/nonexistent/modules", 1); setenv("DYLD_INSERT_LIBRARIES", "/nonexistent/lib.dylib", 1)
    setenv("BASH_ENV", "/nonexistent/startup.sh", 1); setenv("ENV", "/nonexistent/startup.sh", 1)
    defer { unsetenv("PYTHONPATH"); unsetenv("DYLD_INSERT_LIBRARIES"); unsetenv("BASH_ENV"); unsetenv("ENV") }
    (outcome, _, finished) = download(["2.2.4"])
    _ = finished.wait(timeout: .now() + allowed)
    let environment = (try? JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("stub-env-2.2.4.json"))) as? [String: String]) ?? [:]
    try check("downloader: the script gets the app's clean environment",
              environment["PYTHONPATH"] == nil && environment["DYLD_INSERT_LIBRARIES"] == nil
              && environment["BASH_ENV"] == nil && environment["ENV"] == nil
              && environment["PYTHONNOUSERSITE"] == "1" && environment["PATH"] == RuntimeDependencies.environment["PATH"])

    // The plan comes from the real script and config: no network is used.
    let fresh = fixture.appendingPathComponent("fresh sources", isDirectory: true)
    try library.installRuntime(at: fresh)
    let real = ImageDownloader(sources: fresh)
    let planned = try real.plan("1.4.5")
    try check("plan: 1.4.5 with nothing present lists 2.2.4 first, then 1.4.5, each with its host and size",
              planned == [PlannedImage(version: "2.2.4", host: "github.com", size: 228_619_776),
                          PlannedImage(version: "1.4.5", host: "app.box.com", size: 164_460_248)])
    let consent = DownloadCopy.consentText(planned)
    try check("consent text: one line per image, the rights sentence and the checksum sentence",
              consent.hasPrefix("webOS 2.2.4: 229 MB from github.com\nwebOS 1.4.5: 164 MB from app.box.com\n")
              && consent.contains("Downloading them gives you no rights to them.") && consent.hasSuffix("Each file is checked against its expected SHA-256 before use."))

    // Deleting touches only the downloaded files.
    let original = fresh.appendingPathComponent("images/original")
    let kept = ["notes.txt", "SDK 1.4.5.465.vmdk.zip.rejected-x"].map { original.appendingPathComponent($0) }
    for file in kept { try Data("keep".utf8).write(to: file) }
    let archive = original.appendingPathComponent("webOS.2.2.4.480x800.ova")
    try Data("downloaded".utf8).write(to: archive)
    try Data("partial".utf8).write(to: URL(fileURLWithPath: archive.path + ".partial"))
    let template = fresh.appendingPathComponent("images/work/webos224-devshell.qcow2")
    try Data("template".utf8).write(to: template)
    let removed = try real.clear()
    try check("delete: removes the archive and its partial only; other files, templates and devices stay",
              removed.count == 2 && !fileExists(archive) && kept.allSatisfy(fileExists) && fileExists(template))

    // Where an archive came from is what its record says.
    let down = DeviceLibrary.provenance(version: "1.4.5", sha256: "ab", source: .downloaded, profileURL: "https://app.box.com/x")
    let imported = DeviceLibrary.provenance(version: "1.4.5", sha256: "ab", source: .imported, profileURL: "https://app.box.com/x")
    try check("provenance: a download names its host, an import says manual import",
              down["acquired"] as? String == "downloaded" && down["host"] as? String == "app.box.com" && down["profileURL"] as? String == "https://app.box.com/x"
              && imported["acquired"] as? String == "manual import" && imported["profileURL"] as? String == "manual import" && imported["host"] == nil)
    try? fm.removeItem(at: root)
}
