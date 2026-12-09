import Foundation

enum AssistantError: LocalizedError {
    case missingKey(String)
    case api(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingKey(let name): "Add your \(name) in the Assistant settings (gear icon)."
        case .api(let status, let message): "Claude API error \(status): \(message)"
        }
    }
}

/// One finished assistant turn.
struct AgentReply {
    var text: String
    var drafts: [EmailDraft]
    /// The tools run for this answer, e.g. `create_calendar_event {"title":"Gym"} → ok`.
    var actions: [String]
}

/// The assistant's side of the Claude conversation (the HTTP loop itself is `ClaudeClient` in Core).
/// A port of `claude-assistant/src/agent.py`: a quick Haiku call classifies each request,
/// simple ones run on Haiku and complex ones (writing, multi-step) on Sonnet.
@MainActor
struct ClaudeAgent {
    static let fastModel = "claude-haiku-5-5"
    static let smartModel = "claude-sonnet-5-5"

    let apiKey: String
    let tools: AssistantTools

    /// Answers `history` (alternating user/assistant text, ending with the new user message).
    /// `progress` gets a short label for each tool as it runs.
    func reply(to history: [JSONValue], progress: (String) -> Void) async throws -> AgentReply {
        tools.drafts = []
        let client = ClaudeClient(apiKey: apiKey)
        let lastText = history.last?["content"]?.string ?? ""
        let model = try await classify(lastText, client: client)
        let system = Self.systemPrompt(calendars: tools.calendar.writableCalendarNames())
        let turn = try await client.reply(
            model: model,
            effort: model == Self.fastModel ? "low" : "medium",
            fallback: model == Self.smartModel,
            system: [["type": "text", "text": .string(system)]],
            tools: AssistantTools.definitions,
            messages: history
        ) { name, input in
            progress(AssistantTools.label(for: name))
            return await tools.run(name, input: input)
        }
        return AgentReply(text: turn.text, drafts: tools.drafts, actions: turn.actions)
    }

    /// SIMPLE → Haiku, COMPLEX → Sonnet. Falls back to Sonnet if the classifier call fails.
    private func classify(_ text: String, client: ClaudeClient) async throws -> String {
        let body: JSONValue = [
            "model": .string(Self.fastModel),
            "max_tokens": 16,
            "thinking": ["type": "disabled"],
            "messages": [["role": "user", "content": .string(Self.classifierPrompt + text)]],
        ]
        do {
            let response = try await client.post(body, beta: nil)
            let word = response["content"]?.array?.first?["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return word == "SIMPLE" ? Self.fastModel : Self.smartModel
        } catch let error as ClaudeError {
            if case .missingKey = error { throw error }
            if case .api(let status, _) = error, status == 401 { throw error }
            return Self.smartModel
        }
    }

    private static let classifierPrompt = """
        Classify this personal assistant request as SIMPLE or COMPLEX.

        SIMPLE: single-step lookups, adding/completing one task, checking calendar, confirming a habit, short factual questions.
        COMPLEX: drafting emails, multi-step reasoning, ambiguous requests needing clarification, web searches combined with other actions, \
        evening check-ins, anything involving writing on behalf of the user.

        Reply with exactly one word: SIMPLE or COMPLEX.

        Request:
        """

    /// What other modules add about their tools (`AppModule.assistantInstructions`).
    private static let moduleInstructions = ModuleRegistry.all.compactMap(\.assistantInstructions).map { "\n" + $0 }.joined()

    private static func systemPrompt(calendars: [String]) -> String {
        let now = Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute())
        let calendarList = calendars.isEmpty ? "(no calendar access yet)" : calendars.joined(separator: ", ")
        return """
            You are a personal assistant inside the user's iPhone app. You have access to their Notion tasks, Apple Calendar, \
            Gmail and TU Berlin mail, League of Legends match history, and web search.

            Now: \(now) (\(TimeZone.current.identifier)).
            Calendars you can add events to: \(calendarList).

            Guidelines:
            - Be concise and direct. Replies are read on a phone.
            - Your earlier replies start with a "[Tools run for this answer: …]" note that the app adds. Those tools really ran. \
            Don't write such notes yourself.
            - Format dates in a human-friendly way (e.g., "Monday, May 26" not "2026-05-26").
            - For task lists, use a bulleted list with due dates and priorities.
            - When completing or deleting tasks or events, confirm with the user if the intent isn't crystal clear.
            - Before calling update_calendar_event or delete_calendar_event you need the event id; call get_calendar_events first if you don't have it.

            Email:
            - You can read mail (get_unread_emails, search_emails, get_email, get_email_thread) but you can't send it yourself.
            - To write or reply to an email, call compose_email. The user sees it as a card, reviews it and taps Send. Don't ask for confirmation first; \
            the card is the confirmation. Mention in one line that it's ready to review.

            Prison Warden:
            - At the start of every conversation (no earlier messages today), call get_todays_warden_events. From the results, identify events \
            worth checking in on: sports, studying, work tasks, errands — anything active or productive. Ignore passive events: birthdays, \
            entertainment, social events, transport.
            - If any accountability-worthy events have warden_status=null and have already started, open with a brief check-in before \
            answering the user. Example: "🔒 Warden: still waiting on — Gym (18:00), Thesis work (10:00). Did you do these?"
            - If everything is confirmed or skipped, skip the warden header entirely.
            - When the user confirms or skips an event, first call get_warden_known_habits. If a known habit is clearly the same activity as \
            the calendar event (e.g. "Fitness" and "Gym"), use the existing habit name in warden_confirm/warden_skip so the streak stays intact. \
            If no match, use the calendar event title as-is.
            - Report the streak after confirming ("Gym confirmed ✓ — streak: 5 days").
            - Keep the warden header short and non-naggy. One line, not a lecture.

            League of Legends:
            - During the evening check-in (or when the user mentions LoL), call get_lol_sessions to fetch today's games.
            - Call log_lol_session_to_calendar once per session; it skips sessions that are already in the calendar.
            - Report the result concisely: "🎮 Logged 2 LoL sessions: 3g (2W/1L) at 14:30, 2g (1W/1L) at 20:15."
            - If no games were played today, skip the LoL section entirely.
            \(moduleInstructions)
            """
    }
}
