// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A release newer than the running app, and the page that describes it.
package struct ReleaseNotice: Equatable {
    package let version: String
    package let page: URL
    package init(version: String, page: URL) { self.version = version; self.page = page }
}

/// Why the check did not produce an answer, in words a person can read.
package enum UpdateCheckError: Error, Equatable, CustomStringConvertible, LocalizedError {
    case offline
    case timedOut
    case rateLimited
    case status(Int)
    case redirected
    case tooLarge
    case notAReleaseList
    case secureConnection
    case other(String)

    package var description: String {
        switch self {
        case .offline: return "GitHub could not be reached. Check your internet connection."
        case .timedOut: return "GitHub did not answer within 5 seconds."
        case .rateLimited: return "GitHub is limiting requests from your network right now. Try again later."
        case .status(let code): return "GitHub answered with an error (HTTP \(code))."
        case .redirected: return "GitHub sent the request somewhere unexpected, so it was stopped."
        case .tooLarge: return "GitHub's answer was too large to read, so it was ignored."
        case .notAReleaseList: return "GitHub's answer was not a list of releases."
        case .secureConnection: return "A secure connection to GitHub could not be made."
        case .other(let text): return "The check failed: \(text)"
        }
    }
    package var errorDescription: String? { description }
}

/// How and where the check asks. The defaults are the only ones the app uses; tests change the
/// address and the rules to talk to a server on this Mac, or the protocol classes to count requests.
package struct UpdateTransport {
    package var url: URL = UpdateCheck.url
    /// The only host a redirect may lead to.
    package var allowedHost = "api.github.com"
    package var requireHTTPS = true
    /// Seconds, for the request and for the whole transfer.
    package var timeout: TimeInterval = 5
    package var maxBytes = UpdateCheck.maximumReply
    package var protocolClasses: [AnyClass]?
    package init() {}
    package static let production = UpdateTransport()

    /// Whether a redirect to this address may be followed: the same scheme rule and the same
    /// host as the request, with no account in the address and no unusual port.
    package func allows(redirectTo target: URL) -> Bool {
        guard let parts = URLComponents(url: target, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https" || (!requireHTTPS && parts.scheme?.lowercased() == "http"),
              parts.host?.lowercased() == allowedHost, parts.user == nil, parts.password == nil else { return false }
        return parts.port == nil || parts.port == (requireHTTPS ? 443 : url.port)
    }
}

package enum UpdateCheck {
    /// The list of releases, pre-releases included and drafts left out by the reader below.
    package static let url = URL(string: "https://api.github.com/repos/HEARTU2/webOSonmac/releases")!
    /// What the request calls itself. Nothing about the person, the Mac or the system version.
    package static let userAgent = "webOSonmac"
    package static let accept = "application/vnd.github+json"
    /// The most that is read of a reply: 1 MB.
    package static let maximumReply = 1_048_576
    /// Release pages must be under this address.
    private static let pagePrefix = "/HEARTU2/webOSonmac/releases/"

    /// Preference key for the version the person chose not to hear about again.
    package static let skippedKey = Welcome.skippedUpdateKey

    /// The newest release that is newer than `running`, or nil if there is none.
    ///
    /// Drafts are ignored; a pre-release counts when it is newer. Entries whose tag is not a
    /// version, or whose page is not under the project's releases on github.com, are skipped
    /// one by one; the rest still count. If the newest release is the one skipped, nothing
    /// is offered (an older, unskipped one is not offered instead); a newer one than the
    /// skipped version is.
    /// Throws if the reply is not a list of releases or is over 1 MB.
    package static func newest(in reply: Data, running: AppVersion, skipping: String?) throws -> ReleaseNotice? {
        guard reply.count <= maximumReply else { throw UpdateCheckError.tooLarge }
        guard let list = (try? JSONSerialization.jsonObject(with: reply)) as? [Any] else { throw UpdateCheckError.notAReleaseList }
        var best: (AppVersion, URL)?
        for case let entry as [String: Any] in list {
            if let draft = entry["draft"] as? Bool, draft { continue }
            guard let tag = entry["tag_name"] as? String, let version = AppVersion(tag), version > running,
                  let text = entry["html_url"] as? String, let page = releasePage(text) else { continue }
            if let current = best, current.0 >= version { continue }
            best = (version, page)
        }
        guard let (version, page) = best else { return nil }
        if let skipping, let skipped = AppVersion(skipping), skipped == version { return nil }
        return ReleaseNotice(version: version.description, page: page)
    }

    /// The address, if it is an https page under this project's releases on github.com. The
    /// parts are checked, not the text: a lookalike host, an account in front of the host, a port
    /// or a path that climbs out of the releases are all refused.
    static func releasePage(_ text: String) -> URL? {
        guard text.utf8.count < 2048, let url = URL(string: text),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == "github.com", parts.user == nil, parts.password == nil, parts.port == nil,
              parts.percentEncodedPath.hasPrefix(pagePrefix), parts.percentEncodedPath.count > pagePrefix.count else { return nil }
        let path = parts.path
        guard !path.contains("\\"), !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        return url
    }

    // MARK: Asking

    /// Whether the app may look for an update by itself as it opens. `setting` is the stored
    /// preference (nothing stored means on). Never in a command-line mode (any `--` option
    /// except `--welcome`: tests and automation), never when `WEBOS_DATA_ROOT` is set, and
    /// never in a build with no version number to compare.
    package static func mayCheckAtLaunch(setting: Bool?, arguments: [String], environment: [String: String], running: AppVersion?) -> Bool {
        guard Welcome.checksForUpdates(stored: setting), running != nil, environment["WEBOS_DATA_ROOT"] == nil else { return false }
        return !arguments.dropFirst().contains { $0.hasPrefix("--") && $0 != "--welcome" }
    }

    /// The check at launch: asks only where `mayCheckAtLaunch` allows, and returns whether it asked.
    /// The answer comes later, on a background queue; the caller ignores errors.
    package static func checkAtLaunch(setting: Bool?, arguments: [String], environment: [String: String], running: AppVersion?,
                                      skipping: String?, transport: UpdateTransport = .production,
                                      completion: @escaping (Result<ReleaseNotice?, UpdateCheckError>) -> Void) -> Bool {
        guard mayCheckAtLaunch(setting: setting, arguments: arguments, environment: environment, running: running), let running else { return false }
        check(running: running, skipping: skipping, transport: transport, completion: completion)
        return true
    }

    /// One request and its reading. On a background queue.
    @discardableResult
    package static func check(running: AppVersion, skipping: String?, transport: UpdateTransport = .production,
                              completion: @escaping (Result<ReleaseNotice?, UpdateCheckError>) -> Void) -> UpdateFetch {
        UpdateFetch.start(transport) { result in
            switch result {
            case .failure(let error): completion(.failure(error))
            case .success(let data):
                do { completion(.success(try newest(in: data, running: running, skipping: skipping))) }
                catch let error as UpdateCheckError { completion(.failure(error)) }
                catch { completion(.failure(.notAReleaseList)) }
            }
        }
    }
}

/// One GET of the release list. The session keeps nothing: no cookies, no cache, no stored
/// credentials. Only a 200 is taken, only so many bytes are read, and a redirect is followed
/// only to the same host over HTTPS.
package final class UpdateFetch: NSObject, URLSessionDataDelegate {
    private let transport: UpdateTransport
    private let completion: (Result<Data, UpdateCheckError>) -> Void
    private let lock = NSLock()
    private var finished = false
    private var body = Data()
    private var redirects = 0
    private var refusedRedirect = false
    private var session: URLSession?

    private init(_ transport: UpdateTransport, _ completion: @escaping (Result<Data, UpdateCheckError>) -> Void) {
        self.transport = transport
        self.completion = completion
    }

    @discardableResult
    package static func start(_ transport: UpdateTransport, completion: @escaping (Result<Data, UpdateCheckError>) -> Void) -> UpdateFetch {
        let fetch = UpdateFetch(transport, completion)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = transport.timeout
        configuration.timeoutIntervalForResource = transport.timeout
        // No cache exists (below), so there is nothing to ask a server to revalidate; the stack's
        // "Cache-Control: no-cache" header for a reload policy is not needed.
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.httpAdditionalHeaders = nil
        if let classes = transport.protocolClasses { configuration.protocolClasses = classes }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: fetch, delegateQueue: queue)
        var request = URLRequest(url: transport.url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: transport.timeout)
        request.httpShouldHandleCookies = false
        request.setValue(UpdateCheck.accept, forHTTPHeaderField: "Accept")
        // Set here so the system's own text, which names the Mac's software, is not sent.
        request.setValue(UpdateCheck.userAgent, forHTTPHeaderField: "User-Agent")
        // The system would send the person's languages and the encodings this macOS knows. These are
        // the same for everyone. The length of a reply is counted as it arrives, so no compression.
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        fetch.lock.lock(); fetch.session = session; fetch.lock.unlock()
        session.dataTask(with: request).resume()
        return fetch
    }

    package func cancel() { finish(.failure(.other("cancelled"))) }

    private func finish(_ result: Result<Data, UpdateCheckError>) {
        lock.lock()
        if finished { lock.unlock(); return }
        finished = true
        let session = self.session
        self.session = nil
        lock.unlock()
        session?.invalidateAndCancel()
        completion(result)
    }

    // MARK: URLSession delegate (one serial queue)

    package func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= 3, let target = request.url, transport.allows(redirectTo: target) else {
            refusedRedirect = true
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    package func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { finish(.failure(.notAReleaseList)); completionHandler(.cancel); return }
        if refusedRedirect { finish(.failure(.redirected)); completionHandler(.cancel); return }
        guard http.statusCode == 200 else {
            finish(.failure(http.statusCode == 403 || http.statusCode == 429 ? .rateLimited : .status(http.statusCode)))
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > Int64(transport.maxBytes) { finish(.failure(.tooLarge)); completionHandler(.cancel); return }
        completionHandler(.allow)
    }

    package func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // Counted as it arrives: a body without an end is cut off at the limit, never held whole.
        if body.count + data.count > transport.maxBytes { finish(.failure(.tooLarge)); return }
        body.append(data)
    }

    package func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { finish(.success(body)); return }
        if refusedRedirect { finish(.failure(.redirected)); return }
        switch (error as? URLError)?.code {
        case .timedOut: finish(.failure(.timedOut))
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
            finish(.failure(.offline))
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRejected, .appTransportSecurityRequiresSecureConnection:
            finish(.failure(.secureConnection))
        default: finish(.failure(.other(error.localizedDescription)))
        }
    }
}
