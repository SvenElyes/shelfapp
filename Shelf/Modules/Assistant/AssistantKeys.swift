import Foundation

/// API keys, passwords and ids the assistant needs, stored in the iPhone Keychain (never in the code).
/// Values can be typed in the settings screen or pasted at once from `claude-assistant/.env`.
struct AssistantKeys: Sendable {
    enum Key: String, CaseIterable, Sendable {
        // The raw value is the Keychain account; `anthropic` is also read by `ClaudeClient.storedKey`.
        case anthropic, notionToken, notionTasksDB, notionWardenDB, tavily, riotKey, riotID
        case gmailAddress, gmailPassword, tuAddress, tuUsername, tuPassword

        var title: String {
            switch self {
            case .anthropic: "Anthropic API key"
            case .notionToken: "Notion token"
            case .notionTasksDB: "Tasks database ID"
            case .notionWardenDB: "Warden log database ID"
            case .tavily: "Tavily API key"
            case .riotKey: "Riot API key"
            case .riotID: "Riot ID (Name#TAG)"
            case .gmailAddress: "Gmail address"
            case .gmailPassword: "Gmail app password"
            case .tuAddress: "TU email address"
            case .tuUsername: "TU username"
            case .tuPassword: "TU password"
            }
        }

        var isSecret: Bool {
            [.anthropic, .notionToken, .tavily, .riotKey, .gmailPassword, .tuPassword].contains(self)
        }

        /// Variable names in `claude-assistant/.env` (and new ones for mail).
        var envNames: [String] {
            switch self {
            case .anthropic: ["ANTHROPIC_API_KEY"]
            case .notionToken: ["NOTION_TOKEN"]
            case .notionTasksDB: ["NOTION_TASKS_DB_ID"]
            case .notionWardenDB: ["NOTION_WARDEN_LOG_DB_ID"]
            case .tavily: ["TAVILY_API_KEY"]
            case .riotKey: ["RIOT_API_KEY"]
            case .riotID: ["RIOT_SUMMONER_NAME", "RIOT_ID"]
            case .gmailAddress: ["GMAIL_ADDRESS"]
            case .gmailPassword: ["GMAIL_APP_PASSWORD"]
            case .tuAddress: ["TU_EMAIL", "TU_ADDRESS"]
            case .tuUsername: ["TU_USERNAME"]
            case .tuPassword: ["TU_PASSWORD"]
            }
        }
    }

    private var values: [Key: String]

    static func load() -> AssistantKeys {
        AssistantKeys(values: Dictionary(uniqueKeysWithValues: Key.allCases.compactMap { key in
            Keychain.read(key.rawValue).map { (key, $0) }
        }))
    }

    subscript(key: Key) -> String {
        values[key] ?? ""
    }

    static func save(_ value: String, for key: Key) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            Keychain.delete(key.rawValue)
        } else {
            Keychain.write(trimmed, for: key.rawValue)
        }
    }

    /// Reads `KEY=value` lines (a pasted `.env` file) and saves the ones it knows. Returns how many it saved.
    @discardableResult
    static func importEnv(_ text: String) -> Int {
        let values = parseEnv(text)
        for (key, value) in values { save(value, for: key) }
        return values.count
    }

    /// The known keys in `KEY=value` lines, without saving anything. The first matching env name wins; empty values are left out.
    static func parseEnv(_ text: String) -> [Key: String] {
        var env: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), let equals = line.firstIndex(of: "=") else { continue }
            let name = line[..<equals].replacingOccurrences(of: "export ", with: "").trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            env[name] = value
        }
        var values: [Key: String] = [:]
        for key in Key.allCases {
            if let value = key.envNames.lazy.compactMap({ env[$0] }).first, !value.isEmpty {
                values[key] = value
            }
        }
        return values
    }

    // MARK: Clients

    func notion() throws -> NotionTasks {
        guard !self[.notionToken].isEmpty, !self[.notionTasksDB].isEmpty else {
            throw AssistantError.missingKey("Notion token and tasks database ID")
        }
        return NotionTasks(token: self[.notionToken], databaseID: self[.notionTasksDB])
    }

    /// nil when no warden log database is set; the warden then works without streaks, like the Python version.
    func warden() throws -> WardenLog? {
        guard !self[.notionWardenDB].isEmpty else { return nil }
        guard !self[.notionToken].isEmpty else { throw AssistantError.missingKey("Notion token") }
        return WardenLog(token: self[.notionToken], databaseID: self[.notionWardenDB])
    }

    func league() throws -> LeagueClient {
        guard !self[.riotKey].isEmpty, self[.riotID].contains("#") else {
            throw AssistantError.missingKey("Riot API key and Riot ID (Name#TAG)")
        }
        return LeagueClient(apiKey: self[.riotKey], riotID: self[.riotID])
    }

    func search() throws -> WebSearch {
        guard !self[.tavily].isEmpty else { throw AssistantError.missingKey("Tavily API key") }
        return WebSearch(apiKey: self[.tavily])
    }

    /// "gmail" (default) or "tu".
    func mail(_ account: String?) throws -> MailClient {
        if account == "tu" {
            let username = self[.tuUsername].isEmpty ? self[.tuAddress] : self[.tuUsername]
            guard !username.isEmpty, !self[.tuPassword].isEmpty else { throw AssistantError.missingKey("TU Berlin mail login") }
            return MailClient(account: "tu", host: "mail.tu-berlin.de", username: username, password: self[.tuPassword], isGmail: false)
        }
        guard !self[.gmailAddress].isEmpty, !self[.gmailPassword].isEmpty else {
            throw AssistantError.missingKey("Gmail address and app password")
        }
        return MailClient(
            account: "gmail", host: "imap.gmail.com", username: self[.gmailAddress],
            // Google shows app passwords in groups of four; the spaces aren't part of it.
            password: self[.gmailPassword].replacingOccurrences(of: " ", with: ""), isGmail: true
        )
    }

    func address(of account: String) -> String? {
        let address = account == "tu" ? self[.tuAddress] : self[.gmailAddress]
        return address.isEmpty ? nil : address
    }
}
