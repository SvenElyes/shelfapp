import Foundation

enum ClaudeError: LocalizedError {
    case missingKey
    case api(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingKey: "Add your Anthropic API key in the Assistant settings (gear icon)."
        case .api(let status, let message): "Claude API error \(status): \(message)"
        }
    }
}

/// The Claude Messages API over plain HTTP (there is no official Swift SDK), and its tool-use loop.
/// In Core because more than one module talks to Claude (the Assistant, Run's coach).
@MainActor
struct ClaudeClient {
    /// Keychain account of the Anthropic key. The Assistant settings save it there (`AssistantKeys.Key.anthropic`).
    static let keyAccount = "anthropic"
    private static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    /// Enough tool rounds for a full evening check-in; stops a runaway loop.
    private static let maxRounds = 25

    struct ToolResult {
        var text: String
        var isError = false
    }

    /// One finished turn.
    struct Turn {
        var text: String
        /// The tools run for this answer, e.g. `create_calendar_event {"title":"Gym"} → ok`.
        var actions: [String]
    }

    let apiKey: String
    /// Replaces the HTTP request in `reply` (body and beta header in, response JSON out). Only tests set it.
    var transport: ((_ body: JSONValue, _ beta: String?) async throws -> JSONValue)? = nil

    /// The saved Anthropic key, or "" when there is none.
    static var storedKey: String { Keychain.read(keyAccount) ?? "" }

    /// Runs the tool-use loop on `messages` (alternating user/assistant, ending with the new user message) until Claude answers.
    /// `fallback` lets a declined request retry on Anthropic's recommended fallback model.
    func reply(
        model: String, effort: String, fallback: Bool, system: JSONValue, tools: JSONValue, messages history: [JSONValue],
        runTool: (_ name: String, _ input: JSONValue) async -> ToolResult
    ) async throws -> Turn {
        var messages = history
        var actions: [String] = []

        for _ in 0..<Self.maxRounds {
            var fields: [String: JSONValue] = [
                "model": .string(model),
                "max_tokens": 16000,
                "system": system,
                "tools": tools,
                "messages": .array(messages),
                "output_config": ["effort": .string(effort)],
            ]
            if fallback { fields["fallbacks"] = "default" }
            let beta = fallback ? "server-side-fallback-2026-07-01" : nil
            let response = if let transport {
                try await transport(.object(fields), beta)
            } else {
                try await post(.object(fields), beta: beta)
            }
            let content = response["content"]?.array ?? []
            let text = content.filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string }.joined(separator: "\n")

            switch response["stop_reason"]?.string {
            case "tool_use":
                // Content goes back unchanged (thinking blocks included), then every result in one user message.
                messages.append(["role": "assistant", "content": .array(content)])
                var results: [JSONValue] = []
                for block in content where block["type"]?.string == "tool_use" {
                    let name = block["name"]?.string ?? ""
                    let input = block["input"] ?? [:]
                    let result = await runTool(name, input)
                    actions.append("\(name) \(input.text.prefix(200)) → \(result.isError ? "error" : "ok")")
                    results.append([
                        "type": "tool_result",
                        "tool_use_id": block["id"] ?? "",
                        "content": .string(result.text),
                        "is_error": .bool(result.isError),
                    ])
                }
                messages.append(["role": "user", "content": .array(results)])
            case "pause_turn":
                messages.append(["role": "assistant", "content": .array(content)])
            case "refusal":
                return Turn(text: "Claude declined to answer that one.", actions: actions)
            case "max_tokens":
                return Turn(text: text + "\n\n(The answer was cut off.)", actions: actions)
            default:
                return Turn(text: text.isEmpty ? "(No response)" : text, actions: actions)
            }
        }
        return Turn(text: "Stopped after too many steps. Try asking in smaller pieces.", actions: actions)
    }

    /// One Messages API request. 429, 5xx and 529 (overloaded) are retried with backoff.
    func post(_ body: JSONValue, beta: String?) async throws -> JSONValue {
        guard !apiKey.isEmpty else { throw ClaudeError.missingKey }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let beta { request.setValue(beta, forHTTPHeaderField: "anthropic-beta") }
        request.httpBody = try JSONEncoder().encode(body)

        var attempt = 0
        while true {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
            if (200..<300).contains(status) { return json }
            guard status == 429 || status >= 500, attempt < 3 else {
                throw ClaudeError.api(status, json["error"]?["message"]?.string ?? String(decoding: data.prefix(300), as: UTF8.self))
            }
            try await Task.sleep(for: .seconds(2 << attempt))
            attempt += 1
        }
    }
}
