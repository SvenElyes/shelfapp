import Foundation
import Testing
@testable import Shelf

private func local(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
    Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private func movie(_ title: String, year: Int? = nil, kind: String? = nil, alternativeTitles: [String]? = nil) -> FeedMovie {
    FeedMovie(title: title, alternativeTitles: alternativeTitles, year: year, kind: kind)
}

@Suite("TitleMatcher.normalize")
struct NormalizeTests {
    @Test(arguments: [
        ("The Godfather", "godfather"),
        ("Burning (4)", "burning"),
        ("Blade Runner (1982)", "blade runner 1982"),
        ("  A   Clockwork  Orange ", "clockwork orange"),
        ("An American Werewolf in London", "american werewolf in london"),
        ("Anatomy of a Fall", "anatomy of a fall"),
        ("Léon: The Professional", "léon the professional"),
        ("Ame\u{301}lie", "amelie"),
        ("2001: A Space Odyssey", "2001 a space odyssey"),
        ("!!!", ""),
    ])
    func normalizes(_ input: String, _ expected: String) {
        #expect(TitleMatcher.normalize(input) == expected)
    }
}

@Suite("TitleMatcher age rules")
struct AgeTests {
    @Test func lateInTheYearLastYearCountsAsOld() {
        let today = local(2026, 12, 9)
        #expect(TitleMatcher.isOld(2025, today: today))
        #expect(!TitleMatcher.isOld(2026, today: today))
    }

    @Test func untilJuneLastYearIsStillTooRecent() {
        #expect(!TitleMatcher.isOld(2025, today: local(2026, 6, 30)))
        #expect(TitleMatcher.isOld(2024, today: local(2026, 6, 30)))
        #expect(TitleMatcher.isOld(2025, today: local(2026, 7, 1)))
    }

    @Test func missingYearIsNeverOld() {
        #expect(!TitleMatcher.isOld(nil, today: local(2026, 12, 9)))
    }

    @Test func candidates() {
        let today = local(2026, 12, 9)
        #expect(TitleMatcher.isCandidate(movie("Alien", year: 1979), today: today))
        #expect(!TitleMatcher.isCandidate(movie("New", year: 2026), today: today))
        #expect(TitleMatcher.isCandidate(movie("No year"), today: today))
        #expect(TitleMatcher.isCandidate(movie("No year film", kind: "film"), today: today))
        #expect(!TitleMatcher.isCandidate(movie("Shorts night", kind: "programme"), today: today))
    }
}

@Suite("TitleMatcher.matches")
struct MatchTests {
    let today = local(2026, 12, 9)
    let watchlist = [
        WatchlistFilm(title: "In the Mood for Love", year: 2000),
        WatchlistFilm(title: "Alien", year: 1979),
        WatchlistFilm(title: "Hamnet", year: 2026),
        WatchlistFilm(title: "!!!", year: 1990),
    ]

    private func run(_ movies: [FeedMovie], requireOld: Bool = true) -> [TitleMatcher.Match] {
        TitleMatcher.matches(Array(movies.indices), in: movies, watchlist: watchlist, requireOld: requireOld, today: today)
    }

    @Test func exactTitleAndYearGetsTheBonus() throws {
        let match = try #require(run([movie("In the Mood for Love (3)", year: 2000)]).first)
        #expect(match.watchlistIndex == 0)
        #expect(match.score == 103)
        #expect(!match.yearUnverified)
    }

    @Test func wordOrderDoesNotMatter() {
        #expect(run([movie("Mood for Love, In the", year: 2000)]).first?.score == 103)
    }

    @Test func yearOffByOneIsNeutralAndFurtherIsPenalized() {
        #expect(run([movie("Alien", year: 1980)]).first?.score == 100)
        #expect(run([movie("Alien", year: 1990)]).first?.score == 90)
    }

    @Test func sequelWithADifferentYearDoesNotMatch() {
        // "aliens" vs "alien" scores ~90.9, minus 10 for the year gap.
        #expect(run([movie("Aliens", year: 1986)]).isEmpty)
    }

    @Test func alternativeTitlesAreTried() {
        let listing = movie("Fa yeung nin wa", year: 2000, alternativeTitles: ["", "In the Mood for Love"])
        #expect(run([listing]).first?.watchlistIndex == 0)
    }

    @Test func yearlessListingBorrowsTheWatchlistYear() throws {
        let match = try #require(run([movie("Alien")]).first)
        #expect(match.yearUnverified)
        #expect(match.score == 100)
    }

    @Test func yearlessListingOfARecentFilmNeedsRequireOldOff() {
        #expect(run([movie("Hamnet")]).isEmpty)
        #expect(run([movie("Hamnet")], requireOld: false).count == 1)
    }

    @Test func unrelatedTitlesAndEmptyWatchlistTitlesNeverMatch() {
        #expect(run([movie("Paddington", year: 2014), movie("???", year: 1990)]).isEmpty)
    }

    @Test func bestFirstThenListingOrder() {
        let movies = [movie("Alien"), movie("In the Mood for Love", year: 2000), movie("Alien", year: 1979)]
        #expect(run(movies).map(\.movieIndex) == [1, 2, 0])
    }

    @Test func onlyRequestedIndicesAreMatched() {
        let movies = [movie("Alien", year: 1979), movie("In the Mood for Love", year: 2000)]
        let matches = TitleMatcher.matches([1], in: movies, watchlist: watchlist, today: today)
        #expect(matches.map(\.movieIndex) == [1])
    }

    @Test func longTitlesUseTheFallbackAndAgreeWithShortOnes() throws {
        // Over 64 characters, matching uses the plain table instead of bit masks; one wrong letter must cost the same 2 edits.
        let long = String(repeating: "abcdefghij ", count: 7) + "end"
        let typo = String(long.dropLast()) + "x"
        let films = [WatchlistFilm(title: long, year: 1970)]
        let match = try #require(TitleMatcher.matches([0], in: [movie(typo, year: 1970)], watchlist: films, today: today).first)
        let total = Double(TitleMatcher.normalize(long).count * 2)
        #expect(abs(match.score - (100 * (1 - 2 / total) + 3)) < 0.0001)

        let short = "the quick brown fox"
        let shortMatch = try #require(TitleMatcher.matches(
            [0], in: [movie("the quick brown fax", year: 1970)], watchlist: [WatchlistFilm(title: short, year: 1970)], today: today
        ).first)
        let shortTotal = Double(TitleMatcher.normalize(short).count * 2)
        #expect(abs(shortMatch.score - (100 * (1 - 2 / shortTotal) + 3)) < 0.0001)
    }
}

@Suite("Letterboxd watchlist HTML")
struct WatchlistTests {
    let html = """
    <ul class="poster-list">
      <li class="poster-container"><div class="really-lazy-load poster film-poster" data-item-name="In the Mood for Love (2000)" data-item-link="/film/in-the-mood-for-love/"></div></li>
      <li><div class="poster" data-item-name="Tom &amp; Jerry: The Movie (1992)" data-item-link="/film/tom-jerry-the-movie/"></div></li>
      <li><div class="poster" data-item-name="Am&#233;lie (2001)" data-item-link="/film/amelie/"></div></li>
      <li><div class="poster" data-item-name="Caf&#xE9; Society (2016)"></div></li>
      <li><div class="poster" data-item-name="Untitled Project" data-item-link="/film/untitled/"></div></li>
      <li><div class="poster" data-item-name="2001: A Space Odyssey (1968)" data-item-link="/film/2001-a-space-odyssey/"></div></li>
      <li><div class="poster" data-item-name="Weird &bogus; Entity (1999)" data-item-link="/film/weird/"></div></li>
      <li><div data-item-name-other="Not a film"></div></li>
    </ul>
    <div class="pagination"><div class="paginate-pages"><ul>
      <li><a href="/someone/watchlist/page/2/">2</a></li>
      <li><a href="/someone/watchlist/page/12/">12</a></li>
    </ul></div></div>
    <a href="/someone/watchlist/page/99/">unrelated link</a>
    """

    @Test func readsTitlesYearsAndLinks() {
        let films = Watchlist.films(in: html)
        #expect(films.map(\.title) == [
            "In the Mood for Love", "Tom & Jerry: The Movie", "Amélie", "Café Society",
            "Untitled Project", "2001: A Space Odyssey", "Weird &bogus; Entity",
        ])
        #expect(films.map(\.year) == [2000, 1992, 2001, 2016, nil, 1968, 1999])
        #expect(films[0].url == URL(string: "https://letterboxd.com/film/in-the-mood-for-love/"))
        #expect(films[3].url == nil)
    }

    @Test func lastPageComesFromThePaginationOnly() {
        #expect(Watchlist.lastPage(in: html) == 12)
    }

    @Test func noPaginationMeansOnePage() {
        #expect(Watchlist.lastPage(in: "<div>no pages</div>") == 1)
        #expect(Watchlist.films(in: "").isEmpty)
    }
}

@Suite("Rereleases listings")
struct ListingsTests {
    let now = local(2026, 12, 9, 14)

    let watchlist = [
        WatchlistFilm(title: "In the Mood for Love", year: 2000),
        WatchlistFilm(title: "Alien", year: 1979),
        WatchlistFilm(title: "Hamnet", year: 2026),
        WatchlistFilm(title: "Bugonia", year: 2026),
        WatchlistFilm(title: "Zootopia 2", year: 2026),
    ]

    let feedJSON = """
    {
      "scrapedAt": "2026-12-09T06:00:00.123Z",
      "movies": [
        {"title": "In the Mood for Love (3)", "altTitle": "In the Mood for Love", "year": 2000,
         "posterUrl": "https://img.example/mood.jpg", "url": "https://critic.de/mood",
         "showings": {"2026-12-09": {"20:00": [{"cinema": "Babylon"}]}, "2026-12-08": {"18:00": [{"cinema": "Arsenal"}]}}},
        {"title": "Alien", "year": null, "kind": "film", "showings": {"2026-12-10": {"21:00": [{"cinema": null}]}}},
        {"title": "Hamnet", "year": 2026, "posterUrl": "https://img.example/hamnet.jpg",
         "showings": {"2026-12-09": {"19:30": [{"cinema": "Delphi"}]}}},
        {"title": "Hamnet (2)", "showings": {"2026-12-11": {"17:00": [{"cinema": "Odeon"}]}}},
        {"title": "Bugonia", "year": 2026, "showings": {"2026-12-12": {"20:15": [{"cinema": "Kant"}]}}},
        {"title": "Not on the list", "year": 1990, "showings": {"2026-12-09": {"20:00": [{"cinema": "Arsenal"}]}}},
        {"title": "Some Concert", "kind": "programme", "showings": {"2026-12-09": {"20:00": [{"cinema": "Kino"}]}}},
        {"title": "Zootopia 2", "year": 2026, "unusedField": 1}
      ]
    }
    """

    private func build() throws -> RereleaseListings {
        let feed = try JSONDecoder().decode(MovieFeed.self, from: Data(feedJSON.utf8))
        return RereleaseListings.build(feed: feed, isCachedFeed: true, watchlist: watchlist, now: now)
    }

    @Test func oldWatchlistFilmsAreMatchesBestFirst() throws {
        let listings = try build()
        #expect(listings.matches.map(\.title) == ["In the Mood for Love", "Alien"])
        let mood = listings.matches[0]
        #expect(mood.year == 2000)
        #expect(!mood.yearUnverified)
        #expect(mood.posterURL == URL(string: "https://img.example/mood.jpg"))
        #expect(mood.infoURL == URL(string: "https://critic.de/mood"))
        #expect(mood.showtimes.map(\.date) == ["2026-12-08", "2026-12-09"])

        let alien = listings.matches[1]
        #expect(alien.year == 1979)
        #expect(alien.yearUnverified)
    }

    @Test func recentFilmsAreGroupedAndSplitByStartDay() throws {
        let listings = try build()
        #expect(listings.nowShowing.map(\.title) == ["Hamnet"])
        let hamnet = listings.nowShowing[0]
        #expect(hamnet.id == 2)  // the listing with a year and poster
        #expect(hamnet.posterURL == URL(string: "https://img.example/hamnet.jpg"))
        #expect(hamnet.showtimes.map(\.cinema) == ["Delphi", "Odeon"])

        #expect(listings.comingUp.map(\.title) == ["Bugonia"])
    }

    @Test func filmsWithoutShowingsAreLeftOut() throws {
        let listings = try build()
        let all = listings.matches + listings.nowShowing + listings.comingUp
        #expect(!all.contains { $0.title == "Zootopia 2" })
    }

    @Test func counts() throws {
        let listings = try build()
        #expect(listings.totalShowing == 8)
        #expect(listings.totalOld == 2)
        #expect(listings.watchlistCount == 5)
        #expect(listings.isCachedFeed)
        #expect(abs((listings.scrapedAt?.timeIntervalSince1970 ?? 0) - 1_796_796_000.123) < 0.001)
    }

    @Test func emptyWatchlistMatchesNothing() throws {
        let feed = try JSONDecoder().decode(MovieFeed.self, from: Data(feedJSON.utf8))
        let listings = RereleaseListings.build(feed: feed, isCachedFeed: false, watchlist: [], now: now)
        #expect(listings.matches.isEmpty && listings.nowShowing.isEmpty && listings.comingUp.isEmpty)
        #expect(listings.watchlistCount == 0)
    }
}

@Suite("Showtimes")
struct ShowtimeTests {
    @Test func sortsByDateTimeThenCinema() {
        let times = [
            Showtime(date: "2026-12-10", time: "18:00", cinema: "B"),
            Showtime(date: "2026-12-09", time: "20:00", cinema: nil),
            Showtime(date: "2026-12-10", time: "18:00", cinema: "A"),
        ]
        #expect(times.sorted().map(\.cinema) == [nil, "A", "B"])
    }

    @Test func keyAndIsPastUseLocalTime() {
        let now = local(2026, 3, 5, 9, 7)
        #expect(Showtime.key(for: now).date == "2026-03-05")
        #expect(Showtime.key(for: now).time == "09:07")
        #expect(Showtime(date: "2026-03-05", time: "09:06").isPast(now))
        #expect(!Showtime(date: "2026-03-05", time: "09:07").isPast(now))
        #expect(!Showtime(date: "2026-03-06", time: "00:00").isPast(now))
        #expect(Showtime(date: "2026-03-04", time: "23:59").isPast(now))
    }

    @Test func dayParsesTheDate() {
        #expect(Showtime(date: "2026-03-05", time: "09:00").day == Calendar.current.startOfDay(for: local(2026, 3, 5)))
        #expect(Showtime(date: "garbage", time: "09:00").day == nil)
    }

    @Test func feedMovieShowtimesFlattenEveryScreening() {
        let listing = FeedMovie(title: "X", altTitle: "", showings: [
            "2026-12-10": ["18:00": [.init(cinema: "A"), .init(cinema: "B")]],
            "2026-12-09": ["21:00": [.init(cinema: "C")]],
        ])
        #expect(listing.showtimes.map(\.cinema) == ["C", "A", "B"])
        #expect(listing.displayTitle == "X")
    }
}
