import Foundation
import Observation

struct CoachMessage: Codable, Identifiable {
    enum Role: String, Codable { case user, coach, error }

    var id = UUID()
    var role: Role
    var text: String
    var date = Date.now
    /// Tools run for this answer, passed back to Claude so later turns know they really happened.
    var actions: [String]?
}

/// The coach conversation and the running request. Saved to `Documents/run-coach-chat.json`, apart from the Assistant's chat.
/// Unlike the Assistant it doesn't start fresh each day: coaching is one ongoing conversation.
@MainActor @Observable
final class CoachStore {
    static let shared = CoachStore()
    /// How many earlier messages go to Claude with each request.
    private static let contextSize = 20

    private(set) var messages: [CoachMessage] = []
    /// What the current tool is doing ("Checking your runs…"), while a request runs.
    private(set) var status: String?
    private(set) var isWorking = false

    private var task: Task<Void, Never>?
    private static let fileURL = URL.documentsDirectory.appending(path: "run-coach-chat.json")

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL), let saved = try? JSONDecoder().decode([CoachMessage].self, from: data) {
            messages = saved
        }
    }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isWorking else { return }
        messages.append(CoachMessage(role: .user, text: text))
        save()
        let history = apiHistory()
        isWorking = true
        status = "Thinking…"
        task = Task {
            do {
                let agent = CoachAgent(apiKey: ClaudeClient.storedKey)
                let reply = try await agent.reply(to: history) { [weak self] label in self?.status = label }
                messages.append(CoachMessage(role: .coach, text: reply.text, actions: reply.actions))
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                messages.append(CoachMessage(role: .error, text: error.localizedDescription))
            }
            isWorking = false
            status = nil
            task = nil
            save()
        }
    }

    func stop() {
        task?.cancel()
    }

    func clear() {
        stop()
        messages = []
        save()
    }

    /// The latest messages as alternating API turns, ending with the newest user message.
    private func apiHistory() -> [JSONValue] {
        var turns: [(role: String, text: String)] = []
        for message in messages where message.role != .error {
            var text = message.text
            if let actions = message.actions, !actions.isEmpty {
                text = "[Tools run for this answer:\n" + actions.joined(separator: "\n") + "]\n\n" + text
            }
            let role = message.role == .user ? "user" : "assistant"
            // A user message without an answer (it failed) is replaced by the next one.
            if turns.last?.role == role { turns.removeLast() }
            turns.append((role, text))
        }
        var recent = Array(turns.suffix(Self.contextSize))
        while recent.first?.role == "assistant" { recent.removeFirst() }
        return recent.map { ["role": .string($0.role), "content": .string($0.text)] }
    }

    private func save() {
        // The last 200 messages are plenty to scroll back through.
        if let data = try? JSONEncoder().encode(Array(messages.suffix(200))) {
            try? data.write(to: Self.fileURL, options: .atomic)
        }
    }
}
