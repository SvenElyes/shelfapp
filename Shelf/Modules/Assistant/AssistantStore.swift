import Foundation
import Observation
import UserNotifications

struct ChatMessage: Codable, Identifiable {
    enum Role: String, Codable { case user, assistant, error }

    var id = UUID()
    var role: Role
    /// What Claude sees.
    var text: String
    /// What the chat shows instead, if different (e.g. "🔒 Evening check-in").
    var label: String?
    var date = Date.now
    var drafts: [EmailDraft] = []
    /// Tools run for this answer, passed back to Claude so later turns know they really happened.
    var actions: [String]?
}

/// The conversation and the running request. Kept while the app runs; saved to `Documents/assistant-chat.json`.
@MainActor @Observable
final class AssistantStore {
    static let shared = AssistantStore()
    nonisolated static let checkInURL = URL(string: "shelf://assistant/checkin")!
    /// How many earlier messages from today go to Claude with each request.
    private static let contextSize = 12

    private(set) var messages: [ChatMessage] = []
    /// What the current tool is doing ("Checking your calendar…"), while a request runs.
    private(set) var status: String?
    private(set) var isWorking = false
    /// Set when the app was opened from the check-in notification.
    var pendingCheckIn = false

    private let tools = AssistantTools()
    private var task: Task<Void, Never>?
    private static let fileURL = URL.documentsDirectory.appending(path: "assistant-chat.json")

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL), let saved = try? JSONDecoder().decode([ChatMessage].self, from: data) {
            messages = saved
        }
    }

    func send(_ text: String, label: String? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isWorking else { return }
        messages.append(ChatMessage(role: .user, text: text, label: label))
        save()
        let history = apiHistory()
        isWorking = true
        status = "Thinking…"
        task = Task {
            do {
                let agent = ClaudeAgent(apiKey: ClaudeClient.storedKey, tools: tools)
                let reply = try await agent.reply(to: history) { [weak self] label in self?.status = label }
                messages.append(ChatMessage(role: .assistant, text: reply.text, drafts: reply.drafts, actions: reply.actions))
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                messages.append(ChatMessage(role: .error, text: error.localizedDescription))
            }
            isWorking = false
            status = nil
            task = nil
            save()
        }
    }

    func checkIn() {
        pendingCheckIn = false
        send(
            "Evening check-in time. Do the warden check-in as usual, and also fetch and log today's League of Legends sessions to calendar.",
            label: "🔒 Evening check-in"
        )
    }

    func stop() {
        task?.cancel()
    }

    func clear() {
        stop()
        messages = []
        save()
    }

    func markSent(_ draftID: UUID) {
        for index in messages.indices {
            if let draft = messages[index].drafts.firstIndex(where: { $0.id == draftID }) {
                messages[index].drafts[draft].sent = true
            }
        }
        save()
    }

    /// Today's user/assistant messages as alternating API turns, ending with the newest user message.
    /// Earlier days stay on screen but aren't sent, so each day starts a fresh conversation (and the warden check).
    private func apiHistory() -> [JSONValue] {
        var turns: [(role: String, text: String)] = []
        for message in messages where Calendar.current.isDateInToday(message.date) && message.role != .error {
            var text = message.text
            if let actions = message.actions, !actions.isEmpty {
                text = "[Tools run for this answer:\n" + actions.joined(separator: "\n") + "]\n\n" + text
            }
            for draft in message.drafts {
                text += "\n[Email card shown: to \(draft.to.joined(separator: ", ")), subject \"\(draft.subject)\"\(draft.sent ? ", sent" : "")]"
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

/// The daily "time for your check-in" notification. Local notifications work with a free Apple account.
enum CheckInReminder {
    static let enabledKey = "assistant.checkInReminder"
    static let hourKey = "assistant.checkInHour"
    private static let id = "assistant.checkin"

    static func update(enabled: Bool, hour: Int) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        guard enabled, (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = "Evening check-in"
        content.body = "Tap to run the warden check-in and log today's LoL games."
        content.sound = .default
        content.userInfo = ["url": AssistantStore.checkInURL.absoluteString]
        let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: hour, minute: 0), repeats: true)
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
