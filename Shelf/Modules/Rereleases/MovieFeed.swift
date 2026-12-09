import Foundation

/// Original-language (OV/OmU) screenings in Berlin for about the next week, from ovberlin.online
/// (github.com/santistebanc/berlin-cinema). It scrapes critic.de and berlin.de every ~6 hours.
/// Only the fields this module uses are decoded; the feed leaves many of them null.
struct MovieFeed: Decodable {
    var movies: [FeedMovie]
    var scrapedAt: String?

    static let url = URL(string: "https://ovberlin.online/movies.json")!
    private static let cacheURL = URL.cachesDirectory.appending(path: "rereleases-movies.json")

    /// The live feed, or the last one saved if it can't be fetched. `isCached` says which.
    static func fetch() async throws -> (feed: MovieFeed, isCached: Bool) {
        do {
            let data = try await RereleasesHTTP.get(url)
            let feed = try JSONDecoder().decode(MovieFeed.self, from: data)
            try? data.write(to: cacheURL)
            return (feed, false)
        } catch {
            guard let data = try? Data(contentsOf: cacheURL),
                  let feed = try? JSONDecoder().decode(MovieFeed.self, from: data)
            else { throw error }
            return (feed, true)
        }
    }
}

struct FeedMovie: Decodable {
    struct Screening: Decodable {
        var cinema: String?
    }

    /// Often has source junk like "Interstellar (3)"; `altTitle` is the clean version.
    var title: String
    var altTitle: String?
    var originalTitle: String?
    var alternativeTitles: [String]?
    /// Nil for about half the listings: the feed couldn't link them to TMDb/IMDb.
    var year: Int?
    var posterUrl: String?
    /// The film's critic.de page.
    var url: String?
    /// "film", or "programme" for concerts, shorts nights and the like.
    var kind: String?
    /// Date ("2026-10-29") → time ("20:00") → screenings, in Berlin time.
    var showings: [String: [String: [Screening]]]?

    var displayTitle: String {
        if let altTitle, !altTitle.isEmpty { altTitle } else { title }
    }

    var showtimes: [Showtime] {
        (showings ?? [:]).flatMap { date, times in
            times.flatMap { time, screenings in
                screenings.map { Showtime(date: date, time: time, cinema: $0.cinema) }
            }
        }
        .sorted()
    }
}

struct Showtime: Hashable, Comparable {
    /// "2026-10-29"; string order is date order.
    var date: String
    /// "20:00"
    var time: String
    var cinema: String?

    static func < (a: Showtime, b: Showtime) -> Bool {
        (a.date, a.time, a.cinema ?? "") < (b.date, b.time, b.cinema ?? "")
    }
}

/// Plain GETs with a browser User-Agent: Letterboxd shows non-browser clients a bot challenge.
enum RereleasesHTTP {
    struct StatusError: LocalizedError {
        var status: Int
        var url: URL
        var errorDescription: String? { "\(url.host() ?? "The server") answered with error \(status)." }
    }

    static func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
            throw StatusError(status: status, url: url)
        }
        return data
    }
}
