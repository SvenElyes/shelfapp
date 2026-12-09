import Foundation

/// A watchlist film playing in Berlin, merged from one or more feed listings.
struct RereleaseFilm: Identifiable {
    /// Index of its main listing in the feed.
    var id: Int
    var title: String
    var year: Int?
    var yearUnverified = false
    var posterURL: URL?
    /// The film's critic.de page.
    var infoURL: URL?
    var watchlistFilm: WatchlistFilm
    var showtimes: [Showtime]
}

/// Everything the module shows, built from one feed and one watchlist.
struct RereleaseListings {
    /// Old films on the watchlist: the point of the module.
    var matches: [RereleaseFilm]
    /// Other watchlist films (any age) playing today.
    var nowShowing: [RereleaseFilm]
    /// Other watchlist films that only start later in the feed's week.
    var comingUp: [RereleaseFilm]
    var totalShowing: Int
    var totalOld: Int
    var watchlistCount: Int
    var scrapedAt: Date?
    var isCachedFeed: Bool

    static func build(feed: MovieFeed, isCachedFeed: Bool, watchlist: [WatchlistFilm], now: Date) -> RereleaseListings {
        let movies = feed.movies
        let candidates = movies.indices.filter { TitleMatcher.isCandidate(movies[$0], today: now) }
        let matches = TitleMatcher.matches(candidates, in: movies, watchlist: watchlist, today: now)

        let matchFilms = matches.map { match in
            let movie = movies[match.movieIndex]
            let watchlistFilm = watchlist[match.watchlistIndex]
            return RereleaseFilm(
                id: match.movieIndex,
                title: movie.displayTitle,
                // Year-less listings borrow the Letterboxd year (flagged as unverified).
                year: movie.year ?? watchlistFilm.year,
                yearUnverified: match.yearUnverified,
                posterURL: movie.posterUrl.flatMap(URL.init(string:)),
                infoURL: movie.url.flatMap(URL.init(string:)),
                watchlistFilm: watchlistFilm,
                showtimes: movie.showtimes
            )
        }

        // The other watchlist films playing, mostly recent releases. The feed sometimes splits one film into
        // several listings (e.g. one per cinema), so they're grouped by watchlist film.
        let matched = Set(matches.map(\.movieIndex))
        let others = movies.indices.filter { !matched.contains($0) && !(movies[$0].showings ?? [:]).isEmpty }
        var groups: [Int: [Int]] = [:]
        for match in TitleMatcher.matches(others, in: movies, watchlist: watchlist, requireOld: false, today: now) {
            groups[match.watchlistIndex, default: []].append(match.movieIndex)
        }

        let today = Showtime.key(for: now).date
        var nowShowing: [RereleaseFilm] = []
        var comingUp: [RereleaseFilm] = []
        for (watchlistIndex, movieIndices) in groups {
            // The listing with the most metadata gives the title, poster and link.
            let main = movieIndices.max { a, b in
                let (x, y) = (movies[a], movies[b])
                return (x.year != nil ? 1 : 0, x.posterUrl != nil ? 1 : 0) < (y.year != nil ? 1 : 0, y.posterUrl != nil ? 1 : 0)
            }!
            let movie = movies[main]
            let watchlistFilm = watchlist[watchlistIndex]
            let film = RereleaseFilm(
                id: main,
                title: movie.displayTitle,
                year: movie.year ?? watchlistFilm.year,
                posterURL: movie.posterUrl.flatMap(URL.init(string:)),
                infoURL: movie.url.flatMap(URL.init(string:)),
                watchlistFilm: watchlistFilm,
                showtimes: movieIndices.flatMap { movies[$0].showtimes }.sorted()
            )
            if let first = film.showtimes.first, first.date > today {
                comingUp.append(film)
            } else {
                nowShowing.append(film)
            }
        }
        nowShowing.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        comingUp.sort {
            ($0.showtimes[0].date, $0.title.lowercased()) < ($1.showtimes[0].date, $1.title.lowercased())
        }

        return RereleaseListings(
            matches: matchFilms,
            nowShowing: nowShowing,
            comingUp: comingUp,
            totalShowing: movies.count,
            totalOld: movies.count(where: { TitleMatcher.isOld($0.year, today: now) }),
            watchlistCount: watchlist.count,
            scrapedAt: feed.scrapedAt.flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) },
            isCachedFeed: isCachedFeed
        )
    }
}

extension Showtime {
    /// `now` in the feed's format: ("2026-10-29", "20:00"), local (Berlin) time.
    static func key(for now: Date) -> (date: String, time: String) {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        return (String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!),
                String(format: "%02d:%02d", parts.hour!, parts.minute!))
    }

    var day: Date? { try? Date(date, strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) }

    func isPast(_ now: Date) -> Bool {
        let key = Self.key(for: now)
        return (date, time) < (key.date, key.time)
    }
}
