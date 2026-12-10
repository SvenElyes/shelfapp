import Foundation
import Testing
@testable import Shelf

/// Canned responses in order, and every request and wait the client made.
final class FakeHTTP: @unchecked Sendable {
    enum Reply {
        case status(Int, body: String = "", headers: [String: String] = [:])
        case failure(URLError.Code)
    }

    private let lock = NSLock()
    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []
    private(set) var waits: [Duration] = []

    init(_ replies: [Reply]) { self.replies = replies }

    /// A client that answers from `replies`, without jitter and without really sleeping.
    func client(_ retry: RetryPolicy = .standard) -> HTTPClient {
        var retry = retry
        retry.jitter = 0
        return HTTPClient(
            transport: { request in try self.answer(request) },
            sleep: { duration in self.lock.withLock { self.waits.append(duration) } },
            retry: retry
        )
    }

    private func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
        let reply: Reply = lock.withLock {
            requests.append(request)
            return replies.isEmpty ? .status(500, body: "no more canned replies") : replies.removeFirst()
        }
        switch reply {
        case .status(let status, let body, let headers):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            return (Data(body.utf8), response)
        case .failure(let code):
            throw URLError(code)
        }
    }
}

@Suite("HTTPClient")
struct HTTPClientTests {
    let request = URLRequest(url: URL(string: "https://api.example.com/things")!)

    @Test func returnsTheFirstGoodResponse() async throws {
        let fake = FakeHTTP([.status(200, body: "{\"a\":1}")])
        let response = try await fake.client().send(request)
        #expect(response.status == 200)
        #expect(try response.decode([String: Int].self) == ["a": 1])
        #expect(fake.requests.count == 1)
        #expect(fake.waits.isEmpty)
    }

    @Test func retriesServerErrorsWithDoublingWaits() async throws {
        let fake = FakeHTTP([.status(503), .status(502), .status(200)])
        let response = try await fake.client().send(request)
        #expect(response.status == 200)
        #expect(fake.waits == [.seconds(1), .seconds(2)])
    }

    @Test func givesUpAfterMaxRetriesAndReturnsTheLastResponse() async throws {
        let fake = FakeHTTP([.status(503), .status(503), .status(503), .status(503), .status(200)])
        let response = try await fake.client().send(request)
        #expect(response.status == 503)
        #expect(fake.requests.count == 4)
        #expect(fake.waits == [.seconds(1), .seconds(2), .seconds(4)])
    }

    @Test func clientErrorsAreNotRetried() async throws {
        let fake = FakeHTTP([.status(400), .status(200)])
        let response = try await fake.client().send(request)
        #expect(response.status == 400)
        #expect(fake.requests.count == 1)
    }

    @Test func honoursRetryAfterSeconds() async throws {
        let fake = FakeHTTP([.status(429, headers: ["Retry-After": "7"]), .status(200)])
        _ = try await fake.client().send(request)
        #expect(fake.waits == [.seconds(7)])
    }

    @Test func aRetryAfterLongerThanMaxWaitIsNotWaitedOut() async throws {
        let fake = FakeHTTP([.status(429, headers: ["Retry-After": "120"]), .status(200)])
        let response = try await fake.client().send(request)
        #expect(response.status == 429)
        #expect(fake.waits.isEmpty)
    }

    @Test func retryAfterAsAnHTTPDate() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let wait = RetryPolicy.parseRetryAfter(formatter.string(from: .now.addingTimeInterval(10)))
        #expect(wait.map { $0 > .seconds(8) && $0 <= .seconds(10) } == true)
        #expect(RetryPolicy.parseRetryAfter("soon") == nil)
    }

    @Test func aDroppedConnectionIsRetried() async throws {
        let fake = FakeHTTP([.failure(.networkConnectionLost), .status(200)])
        let response = try await fake.client().send(request)
        #expect(response.status == 200)
        #expect(fake.waits == [.seconds(1)])
    }

    @Test func offlineFailsAtOnce() async {
        let fake = FakeHTTP([.failure(.notConnectedToInternet), .status(200)])
        await #expect(throws: URLError.self) { try await fake.client().send(request) }
        #expect(fake.requests.count == 1)
    }

    @Test func postSafeOnlyRetriesTooManyRequests() async throws {
        let fake = FakeHTTP([.status(502), .status(200)])
        let response = try await fake.client(.postSafe).send(request)
        #expect(response.status == 502)

        let dropped = FakeHTTP([.failure(.networkConnectionLost), .status(200)])
        await #expect(throws: URLError.self) { try await dropped.client(.postSafe).send(request) }

        let limited = FakeHTTP([.status(429), .status(200)])
        #expect(try await limited.client(.postSafe).send(request).status == 200)
    }

    @Test func shouldRetryCanVetoARetry() async throws {
        var policy = RetryPolicy.standard
        policy.shouldRetry = { !String(decoding: $0.data, as: UTF8.self).contains("QUOTA") }
        let fake = FakeHTTP([.status(429, body: "QUOTA_EXCEEDED"), .status(200)])
        #expect(try await fake.client(policy).send(request).status == 429)
    }

    @Test func aPerRequestPolicyOverridesTheClients() async throws {
        let fake = FakeHTTP([.status(503), .status(200)])
        #expect(try await fake.client().send(request, retry: .never).status == 503)
    }

    @Test func backoffIsCappedAtMaxWait() async throws {
        var policy = RetryPolicy.standard
        policy.baseDelay = .seconds(20)
        let fake = FakeHTTP([.status(503), .status(503), .status(200)])
        _ = try await fake.client(policy).send(request)
        #expect(fake.waits == [.seconds(20), .seconds(30)])
    }

    @Test func requireOKThrowsAnHTTPErrorNamingTheHost() throws {
        let response = HTTPResponse(status: 404, data: Data("gone".utf8), url: URL(string: "https://letterboxd.com/x"))
        #expect(throws: HTTPError.self) { try response.requireOK() }
        let error = HTTPError(response)
        #expect(error.status == 404)
        #expect(error.body == "gone")
        #expect(error.localizedDescription == "letterboxd.com answered with error 404.")
    }

    @Test func headersAreCaseInsensitive() {
        let response = HTTPResponse(status: 200, headers: ["Retry-After": "3"])
        #expect(response.header("retry-after") == "3")
    }
}
