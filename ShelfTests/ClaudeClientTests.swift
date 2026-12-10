import Foundation
import Testing
@testable import Shelf

/// Stands in for the Messages API at the HTTP level: hands out canned 200 responses in order
/// and keeps every request's JSON body and beta header.
private final class FakeAPI: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [JSONValue]
    private var _requests: [(body: JSONValue, beta: String?)] = []
    private let repeatLast: Bool

    var requests: [(body: JSONValue, beta: String?)] { lock.withLock { _requests } }

    init(_ responses: [JSONValue], repeatLast: Bool = false) {
        self.responses = responses
        self.repeatLast = repeatLast
    }

    @MainActor func client() -> ClaudeClient {
        var client = ClaudeClient(apiKey: "test-key")
        client.http.transport = { request in
            let body = try JSONValue(parsing: String(decoding: request.httpBody ?? Data(), as: UTF8.self))
            let next: JSONValue = self.lock.withLock {
                self._requests.append((body, request.value(forHTTPHeaderField: "anthropic-beta")))
                if self.repeatLast, self.responses.count == 1 { return self.responses[0] }
                return self.responses.removeFirst()
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (try JSONEncoder().encode(next), response)
        }
        return client
    }
}

private func response(_ stop: String, _ content: [JSONValue]) -> JSONValue {
    ["stop_reason": .string(stop), "content": .array(content)]
}

private func text(_ text: String) -> JSONValue {
    ["type": "text", "text": .string(text)]
}

private func toolUse(_ id: String, _ name: String, _ input: JSONValue) -> JSONValue {
    ["type": "tool_use", "id": .string(id), "name": .string(name), "input": input]
}

@MainActor
@Suite("ClaudeClient tool loop")
struct ClaudeClientTests {
    let history: [JSONValue] = [["role": "user", "content": "How far did I run this week?"]]

    private func reply(
        _ api: FakeAPI, fallback: Bool = false,
        runTool: (String, JSONValue) async -> ClaudeClient.ToolResult = { _, _ in .init(text: "unused") }
    ) async throws -> ClaudeClient.Turn {
        try await api.client().reply(
            model: "claude-haiku-5-5", effort: "low", fallback: fallback, system: "You are helpful.",
            tools: [], messages: history, runTool: runTool
        )
    }

    @Test func plainAnswerJoinsTextBlocks() async throws {
        let api = FakeAPI([response("end_turn", [text("First."), ["type": "thinking", "thinking": "hmm"], text("Second.")])])
        let turn = try await reply(api)
        #expect(turn.text == "First.\nSecond.")
        #expect(turn.actions.isEmpty)

        let body = try #require(api.requests.first?.body)
        #expect(body["model"] == "claude-haiku-5-5")
        #expect(body["max_tokens"] == 16000)
        #expect(body["output_config"]?["effort"] == "low")
        #expect(body["system"] == "You are helpful.")
        #expect(body["messages"]?.array == history)
        #expect(body["fallbacks"] == nil)
        #expect(api.requests.first?.beta == nil)
    }

    @Test func fallbackAddsTheFieldAndBetaHeader() async throws {
        let api = FakeAPI([response("end_turn", [text("ok")])])
        _ = try await reply(api, fallback: true)
        #expect(api.requests[0].body["fallbacks"] == "default")
        #expect(api.requests[0].beta == "server-side-fallback-2026-07-01")
    }

    @Test func toolCallsRunAndTheirResultsGoBack() async throws {
        let firstContent = [text("Let me check."), toolUse("t1", "get_runs", ["days": 7]), toolUse("t2", "bad_tool", [:])]
        let api = FakeAPI([
            response("tool_use", firstContent),
            response("end_turn", [text("You ran 12 km.")]),
        ])
        var calls: [String] = []
        let turn = try await reply(api) { name, input in
            calls.append(name)
            return name == "get_runs" ? .init(text: "[{\"km\":12}]") : .init(text: "Unknown tool", isError: true)
        }

        #expect(turn.text == "You ran 12 km.")
        #expect(calls == ["get_runs", "bad_tool"])
        #expect(turn.actions == [#"get_runs {"days":7} → ok"#, "bad_tool {} → error"])

        let messages = try #require(api.requests[1].body["messages"]?.array)
        #expect(messages.count == 3)
        #expect(messages[1] == ["role": "assistant", "content": .array(firstContent)])
        #expect(messages[2]["role"] == "user")
        #expect(messages[2]["content"] == [
            ["type": "tool_result", "tool_use_id": "t1", "content": "[{\"km\":12}]", "is_error": false],
            ["type": "tool_result", "tool_use_id": "t2", "content": "Unknown tool", "is_error": true],
        ])
    }

    @Test func pauseTurnContinuesWithTheSameContent() async throws {
        let paused = [text("Searching…")]
        let api = FakeAPI([response("pause_turn", paused), response("end_turn", [text("Found it.")])])
        let turn = try await reply(api)
        #expect(turn.text == "Found it.")
        let messages = try #require(api.requests[1].body["messages"]?.array)
        #expect(messages.last == ["role": "assistant", "content": .array(paused)])
    }

    @Test func refusal() async throws {
        let turn = try await reply(FakeAPI([response("refusal", [text("partial")])]))
        #expect(turn.text == "Claude declined to answer that one.")
    }

    @Test func cutOffAnswerSaysSo() async throws {
        let turn = try await reply(FakeAPI([response("max_tokens", [text("The long answer")])]))
        #expect(turn.text == "The long answer\n\n(The answer was cut off.)")
    }

    @Test func emptyAnswer() async throws {
        let turn = try await reply(FakeAPI([response("end_turn", [])]))
        #expect(turn.text == "(No response)")
    }

    @Test func runawayLoopStopsAfter25Rounds() async throws {
        let api = FakeAPI([response("tool_use", [toolUse("t", "loop", [:])])], repeatLast: true)
        let turn = try await reply(api) { _, _ in .init(text: "again") }
        #expect(api.requests.count == 25)
        #expect(turn.actions.count == 25)
        #expect(turn.text == "Stopped after too many steps. Try asking in smaller pieces.")
    }

    @Test func transportErrorsPropagate() async {
        struct Offline: Error {}
        var client = ClaudeClient(apiKey: "k")
        client.http.transport = { _ in throw Offline() }
        await #expect(throws: Offline.self) {
            try await client.reply(
                model: "m", effort: "low", fallback: false, system: "", tools: [], messages: [], runTool: { _, _ in .init(text: "") }
            )
        }
    }

    @Test func missingKeyFailsBeforeAnyRequest() async {
        await #expect(throws: ClaudeError.self) {
            _ = try await ClaudeClient(apiKey: "").post(["model": "m"], beta: nil)
        }
    }

    @Test func requestCarriesKeyVersionAndBetaHeaders() async throws {
        let fake = FakeHTTP([.status(200, body: "{}")])
        var client = ClaudeClient(apiKey: "test-key")
        client.http = fake.client(client.http.retry)
        _ = try await client.post(["model": "m"], beta: "some-beta")
        let request = try #require(fake.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "test-key")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "some-beta")
        #expect(request.timeoutInterval == 300)
    }

    @Test func overloadedIsRetriedAfterTwoSeconds() async throws {
        let fake = FakeHTTP([.status(529), .status(200, body: "{}")])
        var client = ClaudeClient(apiKey: "k")
        client.http = fake.client(client.http.retry)
        _ = try await client.post(["model": "m"], beta: nil)
        #expect(fake.waits == [.seconds(2)])
    }

    @Test func apiErrorsCarryClaudesMessage() async {
        let fake = FakeHTTP([.status(400, body: #"{"type":"error","error":{"type":"invalid_request_error","message":"max_tokens: too large"}}"#)])
        var client = ClaudeClient(apiKey: "k")
        client.http = fake.client(client.http.retry)
        do {
            _ = try await client.post(["model": "m"], beta: nil)
            Issue.record("expected an error")
        } catch {
            #expect(error.localizedDescription == "Claude API error 400: max_tokens: too large")
        }
        #expect(fake.requests.count == 1)
    }

    @Test func errorMessages() {
        #expect(ClaudeError.missingKey.errorDescription?.contains("Anthropic API key") == true)
        #expect(ClaudeError.api(529, "Overloaded").errorDescription == "Claude API error 529: Overloaded")
    }
}
