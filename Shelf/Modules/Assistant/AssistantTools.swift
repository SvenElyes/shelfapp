import Foundation

/// Every tool Claude can call, and what runs for each. Kept close to `claude-assistant/src/agent.py`;
/// email changed: mail is read over IMAP and written through the iOS mail sheet (`compose_email`).
@MainActor
final class AssistantTools {
    let calendar = CalendarTool()
    /// Emails Claude wrote during the current turn; shown as cards under its reply.
    var drafts: [EmailDraft] = []

    func run(_ name: String, input: JSONValue) async -> ClaudeClient.ToolResult {
        do {
            return .init(text: try await execute(name, input).text)
        } catch {
            return .init(text: (["error": .string(error.localizedDescription)] as JSONValue).text, isError: true)
        }
    }

    private func execute(_ name: String, _ input: JSONValue) async throws -> JSONValue {
        let keys = AssistantKeys.load()
        switch name {
        case "get_tasks":
            return .array(try await keys.notion().tasks(
                dueBefore: input["due_before"]?.string,
                includeCompleted: input["include_completed"]?.bool ?? false
            ))
        case "create_task":
            let id = try await keys.notion().createTask(
                title: input["title"]?.string ?? "",
                due: input["due"]?.string,
                priority: input["priority"]?.string,
                notes: input["notes"]?.string
            )
            return ["page_id": .string(id)]
        case "complete_task":
            let notion = try keys.notion()
            let id = try await notion.resolveTaskID(input["title_or_id"]?.string ?? "")
            try await notion.updateTask(id, status: "Done")
            return ["status": "done", "page_id": .string(id)]
        case "update_task":
            let notion = try keys.notion()
            let id = try await notion.resolveTaskID(input["title_or_id"]?.string ?? "")
            try await notion.updateTask(
                id, title: input["new_title"]?.string, due: input["new_due"]?.string, priority: input["new_priority"]?.string
            )
            return ["status": "updated", "page_id": .string(id)]

        case "get_calendar_events":
            let start = AssistantDates.parse(input["start"]?.string) ?? Calendar.current.startOfDay(for: .now)
            let end = AssistantDates.parse(input["end"]?.string).map { AssistantDates.endIfDateOnly($0, input["end"]?.string) }
                ?? start.addingTimeInterval(7 * 86400)
            return .array(try await calendar.events(from: start, to: end).map(calendar.json))
        case "create_calendar_event":
            let id = try await calendar.create(
                title: input["title"]?.string ?? "",
                start: input["start"]?.string ?? "",
                end: input["end"]?.string,
                location: input["location"]?.string,
                notes: input["notes"]?.string,
                calendarName: input["calendar_name"]?.string
            )
            return ["status": "created", "id": .string(id)]
        case "update_calendar_event":
            try await calendar.update(
                id: input["id"]?.string ?? "",
                title: input["title"]?.string,
                start: input["start"]?.string,
                end: input["end"]?.string,
                location: input["location"]?.string,
                notes: input["notes"]?.string
            )
            return ["status": "updated"]
        case "delete_calendar_event":
            try await calendar.delete(id: input["id"]?.string ?? "")
            return ["status": "deleted"]

        case "get_todays_warden_events":
            let today = Calendar.current.startOfDay(for: .now)
            let events = try await calendar.events(from: today, to: today.addingTimeInterval(86400))
            let acted = try await keys.warden()?.todaysEntries() ?? [:]
            return .array(events.map { event in
                [
                    "title": .string(event.title ?? ""),
                    "start": event.isAllDay ? "all day" : .string(event.startDate.formatted(.dateTime.hour().minute())),
                    "calendar": JSONValue(event.calendar?.title),
                    "warden_status": JSONValue(acted[event.title ?? ""]),
                ]
            })
        case "get_warden_known_habits":
            guard let warden = try keys.warden() else { return [] }
            return .array(try await warden.knownHabits().map { ["habit": .string($0.habit), "streak": .number(Double($0.streak))] })
        case "warden_confirm":
            guard let warden = try keys.warden() else { throw WardenLog.notSetUp }
            let streak = try await warden.log(input["title"]?.string ?? "", status: "done")
            return ["status": "confirmed", "streak": .number(Double(streak))]
        case "warden_skip":
            guard let warden = try keys.warden() else { throw WardenLog.notSetUp }
            _ = try await warden.log(input["title"]?.string ?? "", status: "skipped")
            return ["status": "skipped"]

        case "get_lol_sessions":
            return .array(try await keys.league().sessions(hoursBack: input["hours_back"]?.int ?? 24))
        case "log_lol_session_to_calendar":
            let start = input["start"]?.string ?? ""
            let end = input["end"]?.string ?? ""
            if try await calendar.hasEvent(titled: "League of Legends", start: start, end: end) {
                return ["status": "already in calendar"]
            }
            let id = try await calendar.create(
                title: input["title"]?.string ?? "League of Legends",
                start: start, end: end, location: nil,
                notes: input["notes"]?.string,
                calendarName: input["calendar_name"]?.string
            )
            return ["status": "created", "id": .string(id)]

        case "web_search":
            return .array(try await keys.search().search(input["query"]?.string ?? "", maxResults: input["max_results"]?.int ?? 5))

        case "get_unread_emails":
            return .array(try await keys.mail(input["account"]?.string).unread(max: input["max_results"]?.int ?? 10).map(\.summary))
        case "search_emails":
            return .array(try await keys.mail(input["account"]?.string)
                .search(input["query"]?.string ?? "", max: input["max_results"]?.int ?? 10).map(\.summary))
        case "get_email":
            let id = try MailID(input["id"]?.string ?? "")
            return try await keys.mail(id.account).message(id).full
        case "get_email_thread":
            return .array(try await keys.mail("gmail").thread(input["thread_id"]?.string ?? "").map(\.full))
        case "compose_email":
            let account = input["account"]?.string == "tu" ? "tu" : "gmail"
            let draft = EmailDraft(
                from: keys.address(of: account),
                to: AssistantTools.addresses(input["to"]),
                cc: AssistantTools.addresses(input["cc"]),
                subject: input["subject"]?.string ?? "",
                body: input["body"]?.string ?? ""
            )
            drafts.append(draft)
            return ["status": "shown to the user as a card; they review and send it themselves"]

        default:
            guard let tool = Self.moduleTools.first(where: { $0.name == name }) else {
                return ["error": .string("Unknown tool: \(name)")]
            }
            return try await tool.run(input)
        }
    }

    /// "a@b.de, c@d.de" or ["a@b.de"] → addresses.
    private static func addresses(_ value: JSONValue?) -> [String] {
        let parts = value?.array?.compactMap(\.string) ?? value?.string?.split(separator: ",").map(String.init) ?? []
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// What the chat shows while a tool runs.
    static func label(for tool: String) -> String {
        switch tool {
        case "get_tasks": "Checking your tasks…"
        case "create_task", "complete_task", "update_task": "Updating Notion…"
        case "get_calendar_events": "Checking your calendar…"
        case "create_calendar_event", "update_calendar_event", "delete_calendar_event": "Updating your calendar…"
        case "get_todays_warden_events", "get_warden_known_habits": "Checking the warden log…"
        case "warden_confirm", "warden_skip": "Logging it…"
        case "get_lol_sessions": "Fetching your LoL games…"
        case "log_lol_session_to_calendar": "Logging LoL to the calendar…"
        case "web_search": "Searching the web…"
        case "get_unread_emails", "search_emails", "get_email", "get_email_thread": "Reading your mail…"
        case "compose_email": "Writing the email…"
        default: moduleTools.first { $0.name == tool }?.label ?? "Working…"
        }
    }

    /// Actions other modules offer (`AppModule.assistantTools`), e.g. Run's runs and workout plans.
    static let moduleTools = ModuleRegistry.all.flatMap(\.assistantTools)

    /// Tool definitions sent with every request: the built-in ones, then the modules'. Fixed for the app's lifetime,
    /// so the prompt cache can reuse them (the breakpoint on the last tool caches the whole list).
    static let definitions: JSONValue = {
        let builtIn: [JSONValue]
        do {
            builtIn = try JSONValue(parsing: definitionsJSON).array ?? []
        } catch {
            fatalError("Assistant tool definitions are not valid JSON: \(error)")
        }
        var all = builtIn + moduleTools.map(\.definition)
        if case .object(var last) = all.last {
            last["cache_control"] = ["type": "ephemeral"]
            all[all.count - 1] = .object(last)
        }
        return .array(all)
    }()

    private static let definitionsJSON = """
        [
          {"name": "get_tasks",
           "description": "Fetch tasks from Notion. Returns a list of tasks with title, due date, status, and priority.",
           "input_schema": {"type": "object", "properties": {
             "due_before": {"type": "string", "description": "ISO date (YYYY-MM-DD). Only return tasks due on or before this date."},
             "include_completed": {"type": "boolean", "description": "Whether to include completed tasks. Defaults to false."}}}},
          {"name": "create_task",
           "description": "Create a new task in Notion.",
           "input_schema": {"type": "object", "properties": {
             "title": {"type": "string", "description": "Task title."},
             "due": {"type": "string", "description": "Due date in ISO format YYYY-MM-DD."},
             "priority": {"type": "string", "enum": ["High", "Medium", "Low"], "description": "Task priority."},
             "notes": {"type": "string", "description": "Optional notes/body."}},
             "required": ["title"]}},
          {"name": "complete_task",
           "description": "Mark a Notion task as done. Provide either the task title (fuzzy match) or its Notion page ID.",
           "input_schema": {"type": "object", "properties": {
             "title_or_id": {"type": "string", "description": "Task title or Notion page UUID."}},
             "required": ["title_or_id"]}},
          {"name": "update_task",
           "description": "Update fields on an existing Notion task.",
           "input_schema": {"type": "object", "properties": {
             "title_or_id": {"type": "string", "description": "Task title or Notion page UUID to identify the task."},
             "new_title": {"type": "string", "description": "New title."},
             "new_due": {"type": "string", "description": "New due date YYYY-MM-DD."},
             "new_priority": {"type": "string", "enum": ["High", "Medium", "Low"], "description": "New priority."}},
             "required": ["title_or_id"]}},
          {"name": "get_calendar_events",
           "description": "Fetch events from Apple Calendar (all calendars on the phone). Each event has an id for updating or deleting it.",
           "input_schema": {"type": "object", "properties": {
             "start": {"type": "string", "description": "Start date YYYY-MM-DD. Defaults to today."},
             "end": {"type": "string", "description": "End date YYYY-MM-DD (inclusive). Defaults to 7 days from start."}}}},
          {"name": "create_calendar_event",
           "description": "Create a new event in Apple Calendar. Give start as a date only (YYYY-MM-DD) for an all-day event.",
           "input_schema": {"type": "object", "properties": {
             "title": {"type": "string", "description": "Event title."},
             "start": {"type": "string", "description": "Start datetime ISO format (YYYY-MM-DDTHH:MM:SS), local time."},
             "end": {"type": "string", "description": "End datetime ISO format. Defaults to 1 hour after start."},
             "location": {"type": "string", "description": "Optional location."},
             "notes": {"type": "string", "description": "Optional notes/description."},
             "calendar_name": {"type": "string", "description": "Which calendar to add to (one of the calendars listed in the system prompt). Defaults to 'Privat'."}},
             "required": ["title", "start"]}},
          {"name": "update_calendar_event",
           "description": "Update an existing Apple Calendar event by its id. Only provided fields are changed. For a repeating event, only this occurrence changes.",
           "input_schema": {"type": "object", "properties": {
             "id": {"type": "string", "description": "id of the event (from get_calendar_events)."},
             "title": {"type": "string", "description": "New event title."},
             "start": {"type": "string", "description": "New start datetime ISO format."},
             "end": {"type": "string", "description": "New end datetime ISO format."},
             "location": {"type": "string", "description": "New location."},
             "notes": {"type": "string", "description": "New notes/description."}},
             "required": ["id"]}},
          {"name": "delete_calendar_event",
           "description": "Delete an Apple Calendar event by its id. For a repeating event, only this occurrence is deleted.",
           "input_schema": {"type": "object", "properties": {
             "id": {"type": "string", "description": "id of the event to delete (from get_calendar_events)."}},
             "required": ["id"]}},
          {"name": "get_todays_warden_events",
           "description": "Fetch today's calendar events with their warden confirmation status. Use this to decide which events to ask about — check in on productive/active events (sports, studying, work tasks) but ignore passive ones (birthdays, entertainment, transport). Each item has: title, start time, calendar name, and warden_status (done/skipped/null).",
           "input_schema": {"type": "object", "properties": {}}},
          {"name": "get_warden_known_habits",
           "description": "Return all habit names that have ever been logged in the Warden Log, with their current streak. Call this before warden_confirm or warden_skip to check if the calendar event title matches an existing habit name. If a known habit is semantically the same as the calendar event (e.g. 'Fitness' vs 'Gym'), use the existing habit name when logging so the streak stays intact.",
           "input_schema": {"type": "object", "properties": {}}},
          {"name": "warden_confirm",
           "description": "Mark a habit as done today. Returns the updated streak count. Use the canonical habit name from get_warden_known_habits if one matches, otherwise use the calendar event title directly (which creates a new habit entry).",
           "input_schema": {"type": "object", "properties": {
             "title": {"type": "string", "description": "Canonical habit name to log as done."}},
             "required": ["title"]}},
          {"name": "warden_skip",
           "description": "Mark a habit as skipped today (streak resets to 0). Use the canonical habit name from get_warden_known_habits if one matches.",
           "input_schema": {"type": "object", "properties": {
             "title": {"type": "string", "description": "Canonical habit name to log as skipped."}},
             "required": ["title"]}},
          {"name": "get_lol_sessions",
           "description": "Fetch recent League of Legends sessions from the Riot API. Groups consecutive games (≤45 min gap) into sessions. Returns session blocks with start/end time, game count, wins/losses, champions played, KDA, a suggested calendar title and notes. Use this during the evening check-in or when the user asks about their LoL games.",
           "input_schema": {"type": "object", "properties": {
             "hours_back": {"type": "integer", "description": "How many hours back to look for games. Defaults to 24."}}}},
          {"name": "log_lol_session_to_calendar",
           "description": "Create a calendar event for a single League of Legends session. Call get_lol_sessions first to get session data, then call this once per session. Skips creation if a LoL event already exists at that time.",
           "input_schema": {"type": "object", "properties": {
             "start": {"type": "string", "description": "Session start datetime ISO format."},
             "end": {"type": "string", "description": "Session end datetime ISO format."},
             "title": {"type": "string", "description": "Event title, e.g. 'League of Legends — 3g 2W/1L (Jinx, Ahri)'."},
             "notes": {"type": "string", "description": "Per-game breakdown as plain text."},
             "calendar_name": {"type": "string", "description": "Which calendar to add to. Defaults to 'Privat'."}},
             "required": ["start", "end", "title"]}},
          {"name": "web_search",
           "description": "Search the web for current information. Use for live data: schedules, news, prices, people, events.",
           "input_schema": {"type": "object", "properties": {
             "query": {"type": "string", "description": "Search query."},
             "max_results": {"type": "integer", "description": "Number of results (default 5)."}},
             "required": ["query"]}},
          {"name": "get_unread_emails",
           "description": "Fetch the newest unread emails in the inbox with id, thread_id (Gmail only), sender, subject, date and the start of the text. Doesn't mark them as read.",
           "input_schema": {"type": "object", "properties": {
             "account": {"type": "string", "enum": ["gmail", "tu"], "description": "Which mailbox: personal Gmail or TU Berlin. Defaults to gmail."},
             "max_results": {"type": "integer", "description": "Max number of messages to return (default 10)."}}}},
          {"name": "search_emails",
           "description": "Search emails, newest first. For gmail the query uses Gmail search syntax (from:, to:, subject:, after:2026/10/01, has:attachment, is:unread …) over all mail; for tu it's plain text matched against the inbox.",
           "input_schema": {"type": "object", "properties": {
             "query": {"type": "string", "description": "Search query."},
             "account": {"type": "string", "enum": ["gmail", "tu"], "description": "Which mailbox. Defaults to gmail."},
             "max_results": {"type": "integer", "description": "Max number of messages to return (default 10)."}},
             "required": ["query"]}},
          {"name": "get_email",
           "description": "Fetch one full email (headers, text body, attachment names) by the id from get_unread_emails or search_emails.",
           "input_schema": {"type": "object", "properties": {
             "id": {"type": "string", "description": "Email id."}},
             "required": ["id"]}},
          {"name": "get_email_thread",
           "description": "Fetch every message of a Gmail conversation by thread_id, oldest first.",
           "input_schema": {"type": "object", "properties": {
             "thread_id": {"type": "string", "description": "Gmail thread id."}},
             "required": ["thread_id"]}},
          {"name": "compose_email",
           "description": "Write an email for the user to send. It appears in the chat as a card; the user reviews it in the iOS mail sheet and sends it themselves. Use it for new emails and replies (for a reply, use 'Re: <subject>' and quote what's needed).",
           "input_schema": {"type": "object", "properties": {
             "to": {"type": "array", "items": {"type": "string"}, "description": "Recipient email addresses."},
             "cc": {"type": "array", "items": {"type": "string"}, "description": "Optional CC addresses."},
             "subject": {"type": "string", "description": "Email subject."},
             "body": {"type": "string", "description": "Email body (plain text)."},
             "account": {"type": "string", "enum": ["gmail", "tu"], "description": "Which address to send from. Defaults to gmail."}},
             "required": ["to", "subject", "body"]}}
        ]
        """
}
