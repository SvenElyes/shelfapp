import Foundation
import Testing
@testable import Shelf

private func local(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

@Suite("AssistantDates")
struct AssistantDatesTests {
    @Test func dateOnlyIsLocalMidnight() {
        #expect(AssistantDates.parse("2026-10-27") == local(2026, 10, 27))
    }

    @Test func localDateTimesWithoutOffset() {
        #expect(AssistantDates.parse("2026-10-27T18:00") == local(2026, 10, 27, 18))
        #expect(AssistantDates.parse("2026-10-27T18:00:00") == local(2026, 10, 27, 18))
        #expect(AssistantDates.parse("2026-10-27 18:30") == local(2026, 10, 27, 18, 30))
        #expect(AssistantDates.parse("  2026-10-27T18:00  ") == local(2026, 10, 27, 18))
    }

    @Test func offsetsAreRespected() {
        let utc = Date(timeIntervalSince1970: 1_793_116_800)  // 2026-10-27T16:00:00Z
        #expect(AssistantDates.parse("2026-10-27T16:00:00Z") == utc)
        #expect(AssistantDates.parse("2026-10-27T17:00:00+01:00") == utc)
    }

    @Test(arguments: [nil, "", "   ", "tomorrow", "27.10.2026"])
    func unparseableIsNil(_ text: String?) {
        #expect(AssistantDates.parse(text) == nil)
    }

    @Test func dateOnlyEndsCoverTheWholeDay() {
        let day = local(2026, 10, 27)
        #expect(AssistantDates.isDateOnly("2026-10-27"))
        #expect(!AssistantDates.isDateOnly("2026-10-27T10:00"))
        #expect(!AssistantDates.isDateOnly(nil))
        #expect(AssistantDates.endIfDateOnly(day, "2026-10-27") == day.addingTimeInterval(86400))
        #expect(AssistantDates.endIfDateOnly(day, "2026-10-27T00:00") == day)
    }

    @Test func formattingRoundTrips() {
        let date = local(2026, 3, 9, 7, 5)
        #expect(AssistantDates.day(date) == "2026-03-09")
        #expect(AssistantDates.parse(AssistantDates.iso(date)) == date)
        #expect(AssistantDates.iso(date).hasPrefix("2026-03-09T07:05:00"))
    }
}

@Suite("AssistantKeys")
struct AssistantKeysTests {
    @Test func parsesADotEnvFile() {
        let env = """
        # Telegram bot settings
        ANTHROPIC_API_KEY=sk-test-123
        export NOTION_TOKEN="ntn_quoted"
        TAVILY_API_KEY = 'single-quoted'
        GMAIL_APP_PASSWORD=abcd efgh ijkl mnop
        TU_PASSWORD=has=equals
        TELEGRAM_TOKEN=not-ours
        RIOT_API_KEY=
        NOTION_TASKS_DB_ID=db1
        """
        let values = AssistantKeys.parseEnv(env)
        #expect(values == [
            .anthropic: "sk-test-123",
            .notionToken: "ntn_quoted",
            .tavily: "single-quoted",
            .gmailPassword: "abcd efgh ijkl mnop",
            .tuPassword: "has=equals",
            .notionTasksDB: "db1",
        ])
    }

    @Test func firstEnvNameWins() {
        #expect(AssistantKeys.parseEnv("RIOT_ID=New#EUW\nRIOT_SUMMONER_NAME=Old#EUW")[.riotID] == "Old#EUW")
        #expect(AssistantKeys.parseEnv("RIOT_ID=New#EUW")[.riotID] == "New#EUW")
        #expect(AssistantKeys.parseEnv("TU_ADDRESS=a@tu-berlin.de")[.tuAddress] == "a@tu-berlin.de")
    }

    @Test func handlesWindowsLineEndingsAndJunk() {
        let values = AssistantKeys.parseEnv("ANTHROPIC_API_KEY=k\r\nno equals sign here\r\n\r\n=novalue")
        #expect(values == [.anthropic: "k"])
    }

    @Test func lastDuplicateLineWins() {
        #expect(AssistantKeys.parseEnv("NOTION_TOKEN=a\nNOTION_TOKEN=b")[.notionToken] == "b")
    }

    @Test func everyKeyHasATitleAndAnEnvName() {
        for key in AssistantKeys.Key.allCases {
            #expect(!key.title.isEmpty)
            #expect(!key.envNames.isEmpty)
        }
    }

    @Test func passwordsAndKeysAreSecretButIDsAreNot() {
        #expect(AssistantKeys.Key.gmailPassword.isSecret)
        #expect(AssistantKeys.Key.anthropic.isSecret)
        #expect(!AssistantKeys.Key.gmailAddress.isSecret)
        #expect(!AssistantKeys.Key.notionTasksDB.isSecret)
    }
}

@Suite("Notion parsing")
struct NotionTests {
    @Test func parsesATaskPage() throws {
        let page = try JSONValue(parsing: """
        {
          "id": "1a2b", "url": "https://notion.so/1a2b", "archived": false,
          "properties": {
            "Task name": {"title": [{"plain_text": "Hand in "}, {"plain_text": "thesis"}]},
            "Due date": {"date": {"start": "2026-12-15"}},
            "Status": {"status": {"name": "In progress"}},
            "Priority": {"select": {"name": "High"}},
            "Effort level": {"select": null}
          }
        }
        """)
        let task = NotionTasks.parse(page)
        #expect(task == [
            "id": "1a2b",
            "title": "Hand in thesis",
            "due": "2026-12-15",
            "status": "In progress",
            "priority": "High",
            "effort": nil,
            "completed": false,
            "url": "https://notion.so/1a2b",
        ])
    }

    @Test func doneTaskWithoutTitleOrDate() throws {
        let page = try JSONValue(parsing: #"{"properties": {"Task name": {"title": []}, "Status": {"status": {"name": "Done"}}}}"#)
        let task = NotionTasks.parse(page)
        #expect(task["title"] == "(no title)")
        #expect(task["completed"] == true)
        #expect(task["due"] == .null)
        #expect(task["id"] == .null)
    }

    @Test func plainTextJoinsRichTextOfAnyType() throws {
        let property = try JSONValue(parsing: #"{"rich_text": [{"plain_text": "a"}, {"plain_text": "b"}]}"#)
        #expect(plainText(property, "rich_text") == "ab")
        #expect(plainText(property) == "")
        #expect(plainText(nil) == "")
    }
}

@Suite("League sessions")
struct LeagueTests {
    private func match(_ minute: Int, _ champion: String, win: Bool, _ k: Int, _ d: Int, _ a: Int, queue: String = "Ranked Solo") -> LeagueClient.Match {
        let start = local(2026, 12, 8, 20).addingTimeInterval(Double(minute) * 60)
        return LeagueClient.Match(
            start: start, end: start.addingTimeInterval(30 * 60), champion: champion, win: win,
            kills: k, deaths: d, assists: a, queue: queue
        )
    }

    @Test func summarizesASession() {
        let games = [
            match(0, "Ahri", win: true, 5, 2, 7),
            match(35, "Lux", win: false, 1, 4, 10, queue: "ARAM"),
            match(70, "Ahri", win: true, 3, 0, 2),
        ]
        let session = LeagueClient.session(games)
        #expect(session["game_count"] == 3)
        #expect(session["wins"] == 2)
        #expect(session["losses"] == 1)
        #expect(session["champions"] == ["Ahri", "Lux"])
        #expect(session["queues"] == ["Ranked Solo", "ARAM"])
        #expect(session["total_kda"] == "9/6/19")
        #expect(session["suggested_title"] == "League of Legends — 3g 2W/1L (Ahri, Lux)")
        #expect(session["suggested_notes"] == """
        Queue: Ranked Solo, ARAM
        KDA: 9/6/19

        1. ✓ Ahri 5/2/7
        2. ✗ Lux 1/4/10
        3. ✓ Ahri 3/0/2
        """)
        #expect(session["start"]?.string == AssistantDates.iso(games[0].start))
        #expect(session["end"]?.string == AssistantDates.iso(games[2].end))
    }

    @Test func titleListsAtMostThreeChampions() {
        let games = ["Ahri", "Lux", "Jinx", "Zed"].enumerated().map { match($0.offset * 35, $0.element, win: false, 0, 1, 0) }
        #expect(LeagueClient.session(games)["suggested_title"] == "League of Legends — 4g 0W/4L (Ahri, Lux, Jinx)")
    }
}

@Suite("Assistant HTTP")
struct AssistantHTTPTests {
    @Test func creatingANotionTaskIsNotRepeatedAfterAServerError() async {
        let fake = FakeHTTP([.status(502, body: #"{"message":"Bad gateway"}"#), .status(200, body: #"{"id":"dup"}"#)])
        var notion = NotionTasks(token: "t", databaseID: "db")
        notion.http = fake.client()
        await #expect(throws: NotionError.self) {
            try await notion.createTask(title: "Thesis", due: nil, priority: nil, notes: nil)
        }
        #expect(fake.requests.count == 1)  // a retry could have created the task twice
    }

    @Test func creatingANotionTaskWaitsOutTheRateLimit() async throws {
        let fake = FakeHTTP([.status(429, headers: ["Retry-After": "1"]), .status(200, body: #"{"id":"page-1"}"#)])
        var notion = NotionTasks(token: "t", databaseID: "db")
        notion.http = fake.client()
        #expect(try await notion.createTask(title: "Thesis", due: nil, priority: nil, notes: nil) == "page-1")
        #expect(fake.waits == [.seconds(1)])
    }

    @Test func notionQueriesAreRetried() async throws {
        let fake = FakeHTTP([.status(503), .status(200, body: #"{"results":[],"has_more":false}"#)])
        var notion = NotionTasks(token: "t", databaseID: "db")
        notion.http = fake.client()
        #expect(try await notion.tasks(dueBefore: nil, includeCompleted: false).isEmpty)
        #expect(fake.requests.count == 2)
        #expect(fake.requests[0].url?.path() == "/v1/databases/db/query")
    }

    @Test func notionErrorsKeepNotionsMessage() async {
        let fake = FakeHTTP([.status(400, body: #"{"message":"Invalid filter"}"#)])
        var notion = NotionTasks(token: "t", databaseID: "db")
        notion.http = fake.client()
        do {
            _ = try await notion.tasks(dueBefore: nil, includeCompleted: false)
            Issue.record("expected an error")
        } catch {
            #expect(error.localizedDescription == "Notion 400: Invalid filter")
        }
    }

    @Test func tavilyErrorsNameTavily() async {
        var search = WebSearch(apiKey: "k")
        search.http = FakeHTTP([.status(401)]).client()
        do {
            _ = try await search.search("weather", maxResults: 3)
            Issue.record("expected an error")
        } catch {
            #expect(error.localizedDescription == "api.tavily.com answered with error 401.")
        }
    }

    @Test func riotRateLimitIsWaitedOut() async throws {
        let fake = FakeHTTP([
            .status(429, headers: ["Retry-After": "2"]),
            .status(200, body: #"{"puuid":"p"}"#),
            .status(200, body: "[]"),
            .status(200, body: "[]"),
        ])
        // LeagueClient caches the account id in UserDefaults, so use an id no earlier run has cached.
        let riotID = "Test\(UUID().uuidString.prefix(8))#EUW"
        defer { UserDefaults.standard.removeObject(forKey: "assistant.puuid.\(riotID)") }
        var league = LeagueClient(apiKey: "k", riotID: riotID)
        league.http = fake.client()
        #expect(try await league.sessions(hoursBack: 24).isEmpty)
        #expect(fake.waits == [.seconds(2)])
        #expect(fake.requests[0].value(forHTTPHeaderField: "X-Riot-Token") == "k")
    }

    @Test func anExpiredRiotKeySaysSo() async {
        var league = LeagueClient(apiKey: "k", riotID: "Test\(UUID().uuidString.prefix(8))#EUW")
        league.http = FakeHTTP([.status(403)]).client()
        do {
            _ = try await league.sessions(hoursBack: 24)
            Issue.record("expected an error")
        } catch {
            #expect(error.localizedDescription.contains("Development keys expire"))
        }
    }
}
