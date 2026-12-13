// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if SWIFT_PACKAGE
import EmulatorCore
#endif

/// Runs scripts/image_download.py, the one downloader the app and the command line
/// share, and turns what it prints into events. It does nothing until asked, and
/// the caller asks only after the person has agreed to the notice.
///
/// The script is started in the same clean environment as every other tool the app
/// runs. Cancelling or quitting ends it with SIGTERM, which leaves its `.partial`
/// file to resume from.
package final class ImageDownloader {
    private let sources: URL
    private let python: String?
    private let script: URL
    private let environment: [String: String]?
    private let callbacks: DispatchQueue
    private let lock = NSLock()
    private var child: Process?
    private var cancelled = false
    private var active = false

    /// `python`, `script` and `environment` are for tests; the app passes none.
    package init(sources: URL, python: String? = nil, script: URL? = nil, environment: [String: String]? = nil,
                 callbacks: DispatchQueue = .main) {
        self.sources = sources
        self.python = python
        self.script = script ?? sources.appendingPathComponent("scripts/image_download.py")
        self.environment = environment
        self.callbacks = callbacks
    }

    // MARK: - Running the script

    private func launch(_ arguments: [String]) throws -> (process: Process, output: Pipe, errors: Pipe) {
        try RuntimeDependencies.requireIntact()
        guard let interpreter = python ?? RuntimeDependencies.executable("python3") else {
            throw RuntimeError(message: "Python is missing, so images cannot be downloaded. Open Dependencies to choose it, or use Import SDK Archive….")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: interpreter)
        // -I: nothing from the user's Python settings or folders is loaded.
        process.arguments = ["-I", "-B", script.path] + arguments + ["--root", sources.path]
        process.environment = environment ?? RuntimeDependencies.environment
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output; process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try process.run()
        return (process, output, errors)
    }

    /// Runs a command that finishes by itself and returns what it printed.
    private func run(_ arguments: [String]) throws -> Data {
        let (process, output, errors) = try launch(arguments)
        var failure = Data()
        let drain = DispatchQueue(label: "image-download.errors")
        let errorsRead = DispatchSemaphore(value: 0)
        drain.async { failure = errors.fileHandleForReading.readDataToEndOfFile(); errorsRead.signal() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        errorsRead.wait()
        guard process.terminationStatus == 0 else {
            let text = String(decoding: failure.suffix(2000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw RuntimeError(message: "The image downloader could not check what is needed (\(process.terminationStatus)). " + text)
        }
        return data
    }

    /// What still has to be downloaded for `version`, its boot-image source first.
    /// Nothing is requested from the network.
    package func plan(_ version: String) throws -> [PlannedImage] {
        let data = try run(["plan", version])
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw RuntimeError(message: "The image downloader gave an answer this app does not understand.")
        }
        return try items.map { item in
            guard let version = item["version"] as? String, let host = item["host"] as? String,
                  let size = (item["size"] as? NSNumber)?.int64Value else {
                throw RuntimeError(message: "The image downloader gave an answer this app does not understand.")
            }
            return PlannedImage(version: version, host: host, size: size)
        }
    }

    /// Removes the downloaded image files (and unfinished downloads) from the app's
    /// images/original folder. The script touches nothing else.
    package func clear() throws -> [String] {
        let data = try run(["clear"])
        return (try? JSONSerialization.jsonObject(with: data) as? [String]) ?? []
    }

    package var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return active }

    // MARK: - Downloading

    /// Fetches each version in turn (only those in `fetching`, when given), then runs `prepare` for it before the next one,
    /// so what is finished stays finished if a later image fails. `event` gets every
    /// line the script prints; `finished` is called once. Both are called on the
    /// callback queue.
    package func start(_ versions: [String], fetching: Set<String>? = nil, event: @escaping (DownloadEvent) -> Void,
                       prepare: ((String) throws -> Void)? = nil,
                       finished: @escaping (Result<Void, Error>) -> Void) {
        lock.lock()
        if active {
            lock.unlock()
            callbacks.async { finished(.failure(RuntimeError(message: "A download is already running."))) }
            return
        }
        active = true; cancelled = false
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async {
            var result: Result<Void, Error> = .success(())
            for version in versions {
                do {
                    if fetching?.contains(version) ?? true {
                        try self.fetch(version) { line in self.callbacks.async { event(line) } }
                    }
                    if self.wasCancelled { throw DownloadCancelled() }
                    try prepare?(version)
                } catch { result = .failure(error); break }
            }
            // A cancel that came while the last image was prepared is still a cancel: the caller
            // must not go on to create or start a device (Cancel Download and Quit).
            if case .success = result, self.wasCancelled { result = .failure(DownloadCancelled()) }
            self.lock.lock(); self.active = false; self.child = nil; self.lock.unlock()
            self.callbacks.async { finished(result) }
        }
    }

    private var wasCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    private func fetch(_ version: String, event: @escaping (DownloadEvent) -> Void) throws {
        if wasCancelled { throw DownloadCancelled() }
        let (process, output, errors) = try launch(["fetch", version])
        ImageDownloader.register(process)
        defer { ImageDownloader.unregister(process) }
        lock.lock(); child = process; let early = cancelled; lock.unlock()
        if early { ImageDownloader.end(process, patience: 5) }
        var stderr = Data()
        let drain = DispatchQueue(label: "image-download.errors")
        let errorsRead = DispatchSemaphore(value: 0)
        drain.async { stderr = errors.fileHandleForReading.readDataToEndOfFile(); errorsRead.signal() }
        var done = false, failure: DownloadFailure?
        var pending = Data()
        func handle(_ line: Data) {
            guard let parsed = DownloadEvent.parse(String(decoding: line, as: UTF8.self)) else { return }
            switch parsed {
            case .done: done = true
            case let .failed(version, code, message): failure = DownloadFailure(version: version, code: code, message: message)
            default: break
            }
            event(parsed)
        }
        let reader = output.fileHandleForReading
        while true {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 0x0A) {
                handle(pending[pending.startIndex..<newline])
                pending = Data(pending[pending.index(after: newline)...])
            }
        }
        if !pending.isEmpty { handle(pending) }
        process.waitUntilExit()
        errorsRead.wait()
        if wasCancelled { throw DownloadCancelled() }
        if done && process.terminationStatus == 0 { return }
        if let failure { throw failure }
        // It ended without saying why: it was killed, or it broke.
        let tail = String(decoding: stderr.suffix(600), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let message = "The download stopped unexpectedly (exit \(process.terminationStatus)). What was received is kept; retry, or use Import SDK Archive…." + (tail.isEmpty ? "" : "\n" + tail)
        let synthetic = DownloadFailure(version: version, code: "network", message: message)
        event(.failed(version: version, code: synthetic.code, message: message))
        throw synthetic
    }

    /// Stops the running download. The unfinished file is kept. `finished` reports it
    /// once the script has ended.
    package func cancel() {
        lock.lock(); cancelled = true; let process = child; lock.unlock()
        if let process, process.isRunning {
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        }
    }

    // MARK: - Every running script, for quitting

    private static let registry = NSLock()
    private static var running: [Process] = []
    private static func register(_ process: Process) { registry.lock(); running.append(process); registry.unlock() }
    private static func unregister(_ process: Process) { registry.lock(); running.removeAll { $0 === process }; registry.unlock() }

    /// SIGTERM, a wait, then SIGKILL if it is still there.
    private static func end(_ process: Process, patience: TimeInterval) {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(patience)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    /// Ends every download this app has started, leaving their unfinished files. Used
    /// when the app quits.
    package static func stopAll() {
        registry.lock(); let all = running; registry.unlock()
        for process in all { end(process, patience: 5) }
    }
}
