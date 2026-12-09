import Foundation

/// A film on a Letterboxd watchlist.
struct WatchlistFilm: Hashable {
    var title: String
    var year: Int?
    var url: URL?
}

/// Reads a public Letterboxd watchlist from its HTML pages, 28 films each.
/// The RSS feed would be simpler, but it's behind a bot challenge for anything that isn't a browser.
enum Watchlist {
    enum FetchError: LocalizedError {
        case userNotFound(String)

        var errorDescription: String? {
            switch self {
            case .userNotFound(let username): "There's no Letterboxd user “\(username)”."
            }
        }
    }

    static func fetch(username: String) async throws -> [WatchlistFilm] {
        // Page 1 links to the last page, so the rest can be fetched side by side.
        let first = try await page(1, username: username)
        let last = min(lastPage(in: first), 50)
        guard last > 1 else { return films(in: first) }

        let rest = try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for number in 2...last {
                group.addTask { (number, try await page(number, username: username)) }
            }
            return try await group.reduce(into: [Int: String]()) { $0[$1.0] = $1.1 }
        }
        return films(in: first) + (2...last).flatMap { films(in: rest[$0] ?? "") }
    }

    private static func page(_ number: Int, username: String) async throws -> String {
        let user = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
        let url = URL(string: "https://letterboxd.com/\(user)/watchlist/page/\(number)/")!
        do {
            return String(decoding: try await RereleasesHTTP.get(url), as: UTF8.self)
        } catch let error as RereleasesHTTP.StatusError where error.status == 404 {
            throw FetchError.userNotFound(username)
        }
    }

    /// Each poster tile carries `data-item-name="Title (Year)"` and `data-item-link="/film/…/"`.
    static func films(in html: String) -> [WatchlistFilm] {
        html.matches(of: /<[^>]*\sdata-item-name="[^"]*"[^>]*>/).compactMap { tag in
            guard let name = tag.output.firstMatch(of: /data-item-name="([^"]*)"/)?.1 else { return nil }
            let link = tag.output.firstMatch(of: /data-item-link="([^"]*)"/)?.1
            let (title, year) = splitYear(decodeEntities(name))
            return WatchlistFilm(
                title: title,
                year: year,
                url: link.flatMap { URL(string: "https://letterboxd.com" + decodeEntities($0)) }
            )
        }
    }

    /// Highest page number in the pagination links, or 1 if there are none.
    static func lastPage(in html: String) -> Int {
        guard let start = html.range(of: "paginate-pages")?.upperBound else { return 1 }
        let end = html[start...].range(of: "</ul>")?.lowerBound ?? html.endIndex
        return html[start..<end].matches(of: /\/page\/(\d+)\//).compactMap { Int($0.1) }.max() ?? 1
    }

    /// "In the Mood for Love (2000)" → ("In the Mood for Love", 2000)
    private static func splitYear(_ name: String) -> (String, Int?) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.wholeMatch(of: /(.*)\((\d{4})\)/) else { return (trimmed, nil) }
        return (match.1.trimmingCharacters(in: .whitespacesAndNewlines), Int(match.2))
    }

    /// Letterboxd escapes `&`, quotes and some other characters in attribute values.
    private static func decodeEntities(_ text: Substring) -> String {
        guard text.contains("&") else { return String(text) }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{a0}"]
        return String(text).replacing(/&(#[xX][0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);/) { match in
            let entity = match.1
            let code: UInt32? = if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                UInt32(entity.dropFirst(2), radix: 16)
            } else if entity.hasPrefix("#") {
                UInt32(entity.dropFirst())
            } else {
                nil
            }
            if let code, let scalar = Unicode.Scalar(code) { return String(scalar) }
            return named[String(entity)] ?? String(match.0)
        }
    }
}
