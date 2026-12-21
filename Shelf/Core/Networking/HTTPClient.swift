import Foundation
import OSLog

/// The one way Shelf makes HTTP requests: retries, logging, and a seam for tests.
///
/// `send` returns the final response whatever its status, because every API reports errors its own way
/// (BVG's "no route" body, Spotify's `reason`, Riot's expired key). Each API wrapper checks the status and
/// throws its own error; wrappers with nothing special to say call `requireOK()`.
/// Auth (Spotify's refresh on 401) and rate limits (Nominatim's 1 request/s) stay in the wrappers.
struct HTTPClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// Performs one request. Tests replace it with canned responses.
    var transport: Transport = { try await URLSession.shared.data(for: $0) }
    /// Waits between attempts. Tests replace it to record the waits instead of sleeping.
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var retry = RetryPolicy.standard

    private static let log = Logger(subsystem: "com.elyles.shelf", category: "http")

    /// Sends `request`, retrying per `retry` (or the client's policy). Throws only when no response came back
    /// (offline, cancelled, out of retries on a dropped connection).
    func send(_ request: URLRequest, retry: RetryPolicy? = nil) async throws -> HTTPResponse {
        let policy = retry ?? self.retry
        var attempt = 0
        while true {
            let started = ContinuousClock.now
            let wait: Duration
            do {
                let (data, urlResponse) = try await transport(request)
                let response = HTTPResponse(data: data, response: urlResponse, url: request.url)
                Self.logResult(request, "\(response.status)", attempt: attempt, since: started)
                guard attempt < policy.maxRetries, let delay = policy.delay(after: response, attempt: attempt) else {
                    return response
                }
                wait = delay
            } catch {
                Self.logResult(request, Self.describe(error), attempt: attempt, since: started)
                guard attempt < policy.maxRetries, let delay = policy.delay(after: error, attempt: attempt) else { throw error }
                wait = delay
            }
            try Task.checkCancellation()
            try await sleep(wait)
            attempt += 1
        }
    }

    /// Host and status are public; the path is private (it can hold a Riot ID, a playlist id or an address).
    /// Headers are never logged: they carry the API keys.
    private static func logResult(_ request: URLRequest, _ outcome: String, attempt: Int, since start: ContinuousClock.Instant) {
        let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
        let method = request.httpMethod ?? "GET"
        let host = request.url?.host() ?? "?"
        let path = request.url?.path() ?? ""
        let retry = attempt > 0 ? " (retry \(attempt))" : ""
        log.info("\(method, privacy: .public) \(host, privacy: .public)\(path, privacy: .private) → \(outcome, privacy: .public) in \(ms) ms\(retry, privacy: .public)")
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? URLError { return "URLError \(error.code.rawValue)" }
        return String(describing: type(of: error))
    }
}

/// A finished HTTP exchange.
struct HTTPResponse: Sendable {
    let status: Int
    let data: Data
    let url: URL?
    /// Header names lowercased.
    private let headers: [String: String]

    init(data: Data, response: URLResponse, url: URL?) {
        let http = response as? HTTPURLResponse
        self.status = http?.statusCode ?? 0
        self.data = data
        self.url = http?.url ?? url
        var headers: [String: String] = [:]
        for (name, value) in http?.allHeaderFields ?? [:] {
            if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
        }
        self.headers = headers
    }

    init(status: Int, data: Data = Data(), url: URL? = nil, headers: [String: String] = [:]) {
        self.status = status
        self.data = data
        self.url = url
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $1 })
    }

    var isOK: Bool { (200..<300).contains(status) }

    func header(_ name: String) -> String? { headers[name.lowercased()] }

    /// The body as `T`.
    func decode<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(T.self, from: data)
    }

    /// The response itself if it's a 2xx, else an `HTTPError`.
    @discardableResult
    func requireOK() throws -> HTTPResponse {
        guard isOK else { throw HTTPError(self) }
        return self
    }
}

/// A non-2xx answer, for APIs without their own error type.
struct HTTPError: LocalizedError, Sendable, Equatable {
    let status: Int
    let host: String
    /// The start of the body, for debugging.
    let body: String

    init(_ response: HTTPResponse) {
        status = response.status
        host = response.url?.host() ?? "The server"
        body = String(decoding: response.data.prefix(300), as: UTF8.self)
    }

    var errorDescription: String? { "\(host) answered with error \(status)." }
}

/// When to try a request again, and how long to wait first.
struct RetryPolicy: Sendable {
    /// Retries after the first attempt.
    var maxRetries = 3
    var statuses: Set<Int> = [429, 500, 502, 503, 504, 529]
    /// Errors worth another attempt. Only a dropped connection by default: it's the common failure on a phone
    /// (the U-Bahn) and fails fast. Offline fails at once (callers fall back to cached data), and a timeout already
    /// waited long enough.
    var transportErrors: Set<URLError.Code> = [.networkConnectionLost]
    /// First wait; each retry doubles it.
    var baseDelay: Duration = .seconds(1)
    /// A `Retry-After` longer than this isn't waited out: the response is returned as it is.
    var maxWait: Duration = .seconds(30)
    /// Up to this fraction is added at random to each backoff wait, so parallel requests don't retry in step.
    var jitter = 0.2
    /// Vetoes a retry the status alone would allow, e.g. Spotify's 429 `QUOTA_EXCEEDED` (waiting won't help).
    var shouldRetry: (@Sendable (HTTPResponse) -> Bool)? = nil

    /// For reads and other requests that are safe to repeat.
    static let standard = RetryPolicy()
    /// For requests that change something and aren't safe to repeat (creating a page, skipping a song).
    /// Retried only when the server certainly didn't act: 429. A dropped connection may have reached it.
    static let postSafe = RetryPolicy(statuses: [429], transportErrors: [])
    static let never = RetryPolicy(maxRetries: 0)

    func delay(after response: HTTPResponse, attempt: Int) -> Duration? {
        guard statuses.contains(response.status), shouldRetry?(response) ?? true else { return nil }
        if let retryAfter = response.header("Retry-After").flatMap(Self.parseRetryAfter) {
            return retryAfter <= maxWait ? retryAfter : nil
        }
        return backoff(attempt)
    }

    func delay(after error: Error, attempt: Int) -> Duration? {
        guard let error = error as? URLError, transportErrors.contains(error.code) else { return nil }
        return backoff(attempt)
    }

    private func backoff(_ attempt: Int) -> Duration {
        let wait = baseDelay * (1 << min(attempt, 10))
        return min(wait * (1 + Double.random(in: 0...max(jitter, 0))), maxWait)
    }

    /// `Retry-After` as seconds ("7") or an HTTP date.
    static func parseRetryAfter(_ value: String) -> Duration? {
        let value = value.trimmingCharacters(in: .whitespaces)
        if let seconds = Double(value) { return .seconds(max(0, seconds)) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value) else { return nil }
        return .seconds(max(0, date.timeIntervalSinceNow))
    }
}
