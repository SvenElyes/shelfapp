import Foundation

/// League of Legends games from the Riot API, grouped into sessions (port of `claude-assistant/src/tools/lol.py`).
/// Note: Riot development keys expire every 24 hours; a personal API key doesn't.
struct LeagueClient: Sendable {
    private static let routingHost = "https://europe.api.riotgames.com"
    /// Games further apart than this start a new session.
    private static let sessionGap: TimeInterval = 45 * 60

    let apiKey: String
    /// "GameName#TagLine".
    let riotID: String
    var http = HTTPClient()

    struct RiotError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Match {
        let start: Date
        let end: Date
        let champion: String
        let win: Bool
        let kills: Int, deaths: Int, assists: Int
        let queue: String
    }

    /// Sessions from the last `hoursBack` hours, oldest first, with a ready-made calendar title and notes.
    func sessions(hoursBack: Int) async throws -> [JSONValue] {
        let puuid = try await puuid()
        let since = Int(Date.now.timeIntervalSince1970) - hoursBack * 3600
        let idsPath = "/lol/match/v5/matches/by-puuid/\(puuid)/ids"
        // Ranked solo first; if there were none, any queue (normals, ARAM).
        var ids: [String] = try await get(idsPath, ["queue": "420", "start": "0", "count": "20", "startTime": "\(since)"])
        if ids.isEmpty {
            ids = try await get(idsPath, ["start": "0", "count": "20", "startTime": "\(since)"])
        }
        var matches: [Match] = []
        for id in ids {
            if let match = try? await match(id, puuid: puuid) { matches.append(match) }
        }
        matches.sort { $0.start < $1.start }

        var groups: [[Match]] = []
        for match in matches {
            if let last = groups.last?.last, match.start.timeIntervalSince(last.end) <= Self.sessionGap {
                groups[groups.count - 1].append(match)
            } else {
                groups.append([match])
            }
        }
        return groups.map(Self.session)
    }

    static func session(_ matches: [Match]) -> JSONValue {
        let wins = matches.filter(\.win).count
        var champions: [String] = []
        var queues: [String] = []
        for match in matches {
            if !champions.contains(match.champion) { champions.append(match.champion) }
            if !queues.contains(match.queue) { queues.append(match.queue) }
        }
        let kda = "\(matches.map(\.kills).reduce(0, +))/\(matches.map(\.deaths).reduce(0, +))/\(matches.map(\.assists).reduce(0, +))"
        let title = "League of Legends — \(matches.count)g \(wins)W/\(matches.count - wins)L (\(champions.prefix(3).joined(separator: ", ")))"
        var notes = ["Queue: \(queues.joined(separator: ", "))", "KDA: \(kda)", ""]
        for (index, match) in matches.enumerated() {
            notes.append("\(index + 1). \(match.win ? "✓" : "✗") \(match.champion) \(match.kills)/\(match.deaths)/\(match.assists)")
        }
        return [
            "start": .string(AssistantDates.iso(matches[0].start)),
            "end": .string(AssistantDates.iso(matches[matches.count - 1].end)),
            "game_count": .number(Double(matches.count)),
            "wins": .number(Double(wins)),
            "losses": .number(Double(matches.count - wins)),
            "champions": .array(champions.map(JSONValue.string)),
            "queues": .array(queues.map(JSONValue.string)),
            "total_kda": .string(kda),
            "suggested_title": .string(title),
            "suggested_notes": .string(notes.joined(separator: "\n")),
        ]
    }

    /// The account's PUUID, cached per Riot ID.
    private func puuid() async throws -> String {
        let cacheKey = "assistant.puuid.\(riotID)"
        if let cached = UserDefaults.standard.string(forKey: cacheKey) { return cached }
        let parts = riotID.split(separator: "#", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw RiotError(message: "Riot ID must look like Name#TAG") }
        let name = parts[0].addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? parts[0]
        let tag = parts[1].addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? parts[1]
        let account: Account = try await get("/riot/account/v1/accounts/by-riot-id/\(name)/\(tag)", [:])
        UserDefaults.standard.set(account.puuid, forKey: cacheKey)
        return account.puuid
    }

    private func match(_ id: String, puuid: String) async throws -> Match? {
        let detail: MatchDetail = try await get("/lol/match/v5/matches/\(id)", [:])
        guard let player = detail.info.participants.first(where: { $0.puuid == puuid }) else { return nil }
        let start = Date(timeIntervalSince1970: detail.info.gameStartTimestamp / 1000)
        let queues = [420: "Ranked Solo", 440: "Ranked Flex", 450: "ARAM", 400: "Normal Draft", 430: "Normal Blind"]
        return Match(
            start: start,
            end: start.addingTimeInterval(detail.info.gameDuration),
            champion: player.championName,
            win: player.win,
            kills: player.kills, deaths: player.deaths, assists: player.assists,
            queue: queues[detail.info.queueId ?? 0] ?? "Custom"
        )
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
        var components = URLComponents(string: Self.routingHost + path)!
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var request = URLRequest(url: components.url!)
        request.setValue(apiKey, forHTTPHeaderField: "X-Riot-Token")
        // Development keys allow 20 requests a second and 100 per 2 minutes, and one request goes out per match:
        // a 429 is waited out (Retry-After) instead of quietly dropping that match from the session.
        let response = try await http.send(request)
        switch response.status {
        case 200..<300: return try response.decode(T.self)
        case 401, 403: throw RiotError(message: "Riot rejected the API key (\(response.status)). Development keys expire after 24 hours; paste a new one in the Assistant settings.")
        default: throw RiotError(message: "Riot API error \(response.status)")
        }
    }

    private struct Account: Decodable { let puuid: String }

    private struct MatchDetail: Decodable {
        struct Info: Decodable {
            let gameStartTimestamp: Double
            let gameDuration: Double
            let queueId: Int?
            let participants: [Participant]
        }
        struct Participant: Decodable {
            let puuid: String
            let championName: String
            let win: Bool
            let kills: Int, deaths: Int, assists: Int
        }
        let info: Info
    }
}

/// Tavily web search (port of `claude-assistant/src/tools/search.py`).
struct WebSearch: Sendable {
    let apiKey: String
    var http = HTTPClient()

    func search(_ query: String, maxResults: Int) async throws -> [JSONValue] {
        var request = URLRequest(url: URL(string: "https://api.tavily.com/search")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["query": .string(query), "max_results": .number(Double(maxResults))] as JSONValue)
        // A search only reads, so the POST is safe to repeat. Errors name Tavily (they used to say "Claude API error").
        let json = try await http.send(request).requireOK().decode(JSONValue.self)
        return (json["results"]?.array ?? []).map {
            ["title": $0["title"] ?? nil, "url": $0["url"] ?? nil, "content": $0["content"] ?? nil]
        }
    }
}
