import Foundation

/// Notion REST API calls, ported from `claude-assistant/src/tools/notion.py` and `warden.py`.
private struct NotionAPI: Sendable {
    let token: String
    var http = HTTPClient()

    func post(_ path: String, _ body: JSONValue) async throws -> JSONValue {
        // A query only reads, so it may be repeated; creating a page may not (it would make a second task).
        try await send("POST", path, body, retry: path.hasSuffix("/query") ? .standard : .postSafe)
    }

    /// Updates set fields to fixed values, so repeating one is harmless.
    func patch(_ path: String, _ body: JSONValue) async throws -> JSONValue {
        try await send("PATCH", path, body, retry: .standard)
    }

    private func send(_ method: String, _ path: String, _ body: JSONValue, retry: RetryPolicy) async throws -> JSONValue {
        var request = URLRequest(url: URL(string: "https://api.notion.com/v1/\(path)")!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        // Notion allows about 3 requests a second and answers 429 with Retry-After when the check-in goes faster.
        let response = try await http.send(request, retry: retry)
        let json = (try? response.decode(JSONValue.self)) ?? .null
        guard response.isOK else {
            throw NotionError(message: "Notion \(response.status): \(json["message"]?.string ?? "request failed")")
        }
        return json
    }

    /// Every page of a database query.
    func queryAll(_ databaseID: String, _ body: JSONValue) async throws -> [JSONValue] {
        var pages: [JSONValue] = []
        var cursor: String?
        repeat {
            var query = body
            if let cursor, case .object(var fields) = query {
                fields["start_cursor"] = .string(cursor)
                query = .object(fields)
            }
            let data = try await post("databases/\(databaseID)/query", query)
            pages += data["results"]?.array ?? []
            cursor = data["has_more"]?.bool == true ? data["next_cursor"]?.string : nil
        } while cursor != nil
        return pages
    }
}

struct NotionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Plain text of a title or rich-text property.
func plainText(_ property: JSONValue?, _ type: String = "title") -> String {
    property?[type]?.array?.compactMap { $0["plain_text"]?.string }.joined() ?? ""
}

/// The tasks database. Property names match the user's Notion setup (`config.py`).
struct NotionTasks: Sendable {
    private static let title = "Task name", date = "Due date", status = "Status", priority = "Priority", effort = "Effort level"

    let token: String
    let databaseID: String
    var http = HTTPClient()
    private var api: NotionAPI { NotionAPI(token: token, http: http) }

    init(token: String, databaseID: String) {
        self.token = token
        self.databaseID = databaseID
    }

    func tasks(dueBefore: String?, includeCompleted: Bool) async throws -> [JSONValue] {
        var filters: [JSONValue] = []
        if !includeCompleted {
            filters.append(["property": .string(Self.status), "status": ["does_not_equal": "Done"]])
        }
        if let dueBefore, let date = AssistantDates.parse(dueBefore) {
            filters.append(["property": .string(Self.date), "date": ["on_or_before": .string(AssistantDates.day(date))]])
        }
        var body: JSONValue = ["page_size": 100]
        if case .object(var fields) = body, !filters.isEmpty {
            fields["filter"] = filters.count == 1 ? filters[0] : ["and": .array(filters)]
            body = .object(fields)
        }
        let pages = try await api.queryAll(databaseID, body)
        let tasks = pages.filter { $0["archived"]?.bool != true && $0["in_trash"]?.bool != true }.map(Self.parse)
        // Undated tasks last, like the Python version.
        return tasks.sorted { ($0["due"]?.string ?? "9999") < ($1["due"]?.string ?? "9999") }
    }

    static func parse(_ page: JSONValue) -> JSONValue {
        let properties = page["properties"]
        let title = plainText(properties?[Self.title])
        let status = properties?[Self.status]?["status"]?["name"]?.string
        return [
            "id": page["id"] ?? nil,
            "title": .string(title.isEmpty ? "(no title)" : title),
            "due": properties?[Self.date]?["date"]?["start"] ?? nil,
            "status": JSONValue(status),
            "priority": properties?[Self.priority]?["select"]?["name"] ?? nil,
            "effort": properties?[Self.effort]?["select"]?["name"] ?? nil,
            "completed": .bool(status == "Done"),
            "url": page["url"] ?? nil,
        ]
    }

    func createTask(title: String, due: String?, priority: String?, notes: String?) async throws -> String {
        var properties: [String: JSONValue] = [
            Self.title: ["title": [["text": ["content": .string(title)]]]],
            Self.status: ["status": ["name": "Not started"]],
        ]
        if let due = AssistantDates.parse(due) {
            properties[Self.date] = ["date": ["start": .string(AssistantDates.day(due))]]
        }
        if let priority {
            properties[Self.priority] = ["select": ["name": .string(priority.capitalized)]]
        }
        var body: [String: JSONValue] = ["parent": ["database_id": .string(databaseID)], "properties": .object(properties)]
        if let notes, !notes.isEmpty {
            body["children"] = [[
                "object": "block", "type": "paragraph",
                "paragraph": ["rich_text": [["type": "text", "text": ["content": .string(notes)]]]],
            ]]
        }
        return try await api.post("pages", .object(body))["id"]?.string ?? ""
    }

    func updateTask(_ id: String, title: String? = nil, due: String? = nil, priority: String? = nil, status: String? = nil) async throws {
        var properties: [String: JSONValue] = [:]
        if let title { properties[Self.title] = ["title": [["text": ["content": .string(title)]]]] }
        if let due = AssistantDates.parse(due) { properties[Self.date] = ["date": ["start": .string(AssistantDates.day(due))]] }
        if let priority { properties[Self.priority] = ["select": ["name": .string(priority.capitalized)]] }
        if let status { properties[Self.status] = ["status": ["name": .string(status)]] }
        guard !properties.isEmpty else { return }
        _ = try await api.patch("pages/\(id)", ["properties": .object(properties)])
    }

    /// A page id as is, or the one open task whose title contains the text.
    func resolveTaskID(_ titleOrID: String) async throws -> String {
        if titleOrID.wholeMatch(of: /[0-9a-fA-F]{8}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{12}/) != nil {
            return titleOrID
        }
        let needle = titleOrID.lowercased()
        let matches = try await tasks(dueBefore: nil, includeCompleted: false)
            .filter { ($0["title"]?.string ?? "").lowercased().contains(needle) }
        guard let first = matches.first else { throw NotionError(message: "No task found matching '\(titleOrID)'") }
        guard matches.count == 1 else {
            let titles = matches.compactMap { $0["title"]?.string }.joined(separator: ", ")
            throw NotionError(message: "Ambiguous match for '\(titleOrID)': \(titles)")
        }
        return first["id"]?.string ?? ""
    }
}

/// The warden log database: one row per habit per day, Status done | skipped.
struct WardenLog: Sendable {
    static let notSetUp = NotionError(message: "No warden log database is set. Add its ID in the Assistant settings.")
    private static let title = "Habit", date = "Date", status = "Status"

    let token: String
    let databaseID: String
    var http = HTTPClient()
    private var api: NotionAPI { NotionAPI(token: token, http: http) }

    init(token: String, databaseID: String) {
        self.token = token
        self.databaseID = databaseID
    }

    /// Habit title → "done" | "skipped" for today.
    func todaysEntries() async throws -> [String: String] {
        let body: JSONValue = ["filter": ["property": .string(Self.date), "date": ["equals": .string(AssistantDates.day(.now))]]]
        var entries: [String: String] = [:]
        for page in try await api.queryAll(databaseID, body) {
            let properties = page["properties"]
            entries[plainText(properties?[Self.title])] = properties?[Self.status]?["select"]?["name"]?.string ?? ""
        }
        return entries
    }

    func knownHabits() async throws -> [(habit: String, streak: Int)] {
        let pages = try await api.post("databases/\(databaseID)/query", ["page_size": 100])["results"]?.array ?? []
        var seen: [String] = []
        for page in pages {
            let title = plainText(page["properties"]?[Self.title])
            if !title.isEmpty, !seen.contains(title) { seen.append(title) }
        }
        var habits: [(String, Int)] = []
        for title in seen {
            habits.append((title, try await streak(title)))
        }
        return habits
    }

    /// Writes today's entry and returns the streak after it.
    func log(_ title: String, status: String) async throws -> Int {
        _ = try await api.post("pages", [
            "parent": ["database_id": .string(databaseID)],
            "properties": [
                Self.title: ["title": [["text": ["content": .string(title)]]]],
                Self.date: ["date": ["start": .string(AssistantDates.day(.now))]],
                Self.status: ["select": ["name": .string(status)]],
            ],
        ])
        return try await streak(title)
    }

    /// Consecutive days up to today marked done.
    private func streak(_ title: String) async throws -> Int {
        let pages = try await api.post("databases/\(databaseID)/query", [
            "filter": ["property": .string(Self.title), "title": ["equals": .string(title)]],
            "sorts": [["property": .string(Self.date), "direction": "descending"]],
            "page_size": 90,
        ])["results"]?.array ?? []
        var streak = 0
        var expected = Date.now
        for page in pages {
            let properties = page["properties"]
            guard let day = properties?[Self.date]?["date"]?["start"]?.string else { continue }
            guard day.prefix(10) == AssistantDates.day(expected), properties?[Self.status]?["select"]?["name"]?.string == "done" else { break }
            streak += 1
            expected = Calendar.current.date(byAdding: .day, value: -1, to: expected)!
        }
        return streak
    }
}
