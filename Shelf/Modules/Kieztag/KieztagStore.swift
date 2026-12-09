import Foundation
import Observation

/// Loads Kieztag dates, locates their venues and checks commutes, in three stages that each report progress,
/// so the screen can show what is still loading. Kept for the app's lifetime, so reopening the module is instant.
@MainActor @Observable
final class KieztagStore {
    static let shared = KieztagStore()

    enum PageState: Equatable {
        case idle, loading
        /// `offline`: bsr.de couldn't be reached, so this is the page saved at `fetchedAt`.
        case loaded(fetchedAt: Date, offline: Bool)
        case failed(String)
    }

    enum JourneyState: Equatable {
        case loading
        case done(TransitJourney?)
        case failed
    }

    // Stage 1: dates from bsr.de.
    private(set) var page = PageState.idle
    private(set) var events: [Kieztag] = []

    // Stage 2: venue coordinates, by `Kieztag.geoKey`.
    private(set) var locations: [String: KieztagGeocoder.Lookup] = [:]
    /// Venues waiting for a lookup, in lookup order. Empty when everything known is located.
    private(set) var toLocate: [String] = []
    private(set) var locatedThisRun = 0
    /// Set when a lookup failed on the network; the rest wait for the next refresh.
    private(set) var locateError: String?
    private var locateTask: Task<Void, Never>?

    // Stage 3: commutes, by origin and Kieztag.
    private(set) var journeys: [JourneyKey: JourneyState] = [:]
    /// Bumped by pull to refresh, so the screen checks the commutes it just cleared again.
    private(set) var refreshes = 0

    struct JourneyKey: Hashable {
        let origin: TransitPlace
        let kieztag: String
    }

    nonisolated private static let pageFile = URL.cachesDirectory.appending(path: "kieztag-page.html")
    private static let pageTTL: TimeInterval = 6 * 3600
    nonisolated private static let userAgent = "Shelf-Kieztag/1.0 (personal iOS app, non-commercial)"

    var isLocating: Bool { locateTask != nil && !toLocate.isEmpty }

    /// Loads the dates unless they're fresh (`force`: pull to refresh), then locates new venues in the background.
    func load(force: Bool = false) async {
        if page == .loading { return }
        // Pull to refresh also retries commutes that failed (BVG busy or offline).
        if force {
            journeys = journeys.filter { $0.value != .failed }
            refreshes += 1
        }
        if !force, case .loaded(let fetchedAt, false) = page, Date.now.timeIntervalSince(fetchedAt) < Self.pageTTL { return }
        let previous = page
        page = .loading
        do {
            let (html, fetchedAt, offline) = try await Self.fetchPage()
            let parsed = KieztagPage.parse(html)
            guard !parsed.isEmpty else {
                page = .failed("Couldn't read the Kieztag tables on bsr.de. The page layout may have changed.")
                return
            }
            events = parsed
            page = .loaded(fetchedAt: fetchedAt, offline: offline)
        } catch {
            page = events.isEmpty ? .failed("Couldn't load Kieztag dates from bsr.de: \(error.localizedDescription)") : previous
            return
        }
        await startLocating()
    }

    /// Fetches bsr.de, saving the page; falls back to the saved page when offline.
    nonisolated private static func fetchPage() async throws -> (String, Date, Bool) {
        do {
            var request = URLRequest(url: KieztagPage.url, timeoutInterval: 20)
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, let html = String(data: data, encoding: .utf8) else {
                throw URLError(.badServerResponse)
            }
            try? data.write(to: pageFile, options: .atomic)
            return (html, .now, false)
        } catch {
            guard let data = try? Data(contentsOf: pageFile), let html = String(data: data, encoding: .utf8) else { throw error }
            let saved = (try? pageFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return (html, saved, true)
        }
    }

    // MARK: Stage 2

    /// Upcoming, not cancelled Kieztage: the ones worth locating.
    private func needingLocation(now: Date = .now) -> [Kieztag] {
        events.filter { !$0.cancelled && $0.endsAt > now }
    }

    private func startLocating() async {
        let keys = needingLocation().map(\.geoKey)
        locations.merge(await KieztagGeocoder.shared.cached(keys)) { $1 }
        locateTask?.cancel()
        var seen = Set<String>()
        // Soonest first, so the next weeks are complete first.
        toLocate = needingLocation().map(\.geoKey).filter { locations[$0] == nil && seen.insert($0).inserted }
        locatedThisRun = 0
        locateError = nil
        guard !toLocate.isEmpty else {
            locateTask = nil
            return
        }
        locateTask = Task { await locateQueued() }
    }

    private func locateQueued() async {
        defer { locateTask = nil }
        while let key = toLocate.first, !Task.isCancelled {
            guard let kieztag = events.first(where: { $0.geoKey == key }) else {
                toLocate.removeFirst()
                continue
            }
            do {
                locations[key] = try await KieztagGeocoder.shared.locate(kieztag)
                toLocate.removeFirst()
                locatedThisRun += 1
            } catch is CancellationError {
                return
            } catch {
                locateError = error.localizedDescription
                return
            }
        }
    }

    // MARK: Stage 3

    /// Checks commutes from `origin` to these Kieztage that haven't been checked yet, 6 at a time.
    func checkJourneys(from origin: TransitPlace, to kieztage: [(Kieztag, KieztagLocation)], now: Date = .now) async {
        let todo = kieztage.filter { journeys[JourneyKey(origin: origin, kieztag: $0.0.id)] == nil }
        for (kieztag, _) in todo { journeys[JourneyKey(origin: origin, kieztag: kieztag.id)] = .loading }
        let client = BVGClient()
        await withTaskGroup(of: (String, JourneyState).self) { group in
            var queue = todo[...]
            func next() {
                guard let (kieztag, location) = queue.popFirst() else { return }
                // Leave at the start time, or now if it's already running.
                let departure = max(kieztag.startsAt, now)
                let destination = TransitPlace(
                    kind: .address, stopID: nil, name: kieztag.query, detail: "\(kieztag.plz) Berlin",
                    latitude: location.latitude, longitude: location.longitude
                )
                group.addTask {
                    do {
                        return (kieztag.id, .done(try await client.journey(from: origin, to: destination, departure: departure)))
                    } catch {
                        return (kieztag.id, .failed)
                    }
                }
            }
            for _ in 0..<6 { next() }
            for await (id, state) in group {
                journeys[JourneyKey(origin: origin, kieztag: id)] = state
                next()
            }
        }
        // Cancelled (the view went away or the inputs changed): don't leave spinners behind for next time.
        for (key, state) in journeys where state == .loading && key.origin == origin {
            journeys[key] = nil
        }
    }

    // MARK: Results

    func results(from origin: TransitPlace, days: Int, check: Int, now: Date = .now) -> KieztagResults {
        let horizon = days > 0 ? now.addingTimeInterval(TimeInterval(days) * 86400) : nil
        let upcoming = events.filter { $0.endsAt > now && (horizon == nil || $0.startsAt <= horizon!) }

        var located: [(Kieztag, KieztagLocation)] = []
        var pending: [Kieztag] = []
        var notFound: [Kieztag] = []
        for kieztag in upcoming where !kieztag.cancelled {
            switch locations[kieztag.geoKey] {
            case .found(let location): located.append((kieztag, location))
            case .notFound: notFound.append(kieztag)
            case nil: pending.append(kieztag)
            }
        }
        func km(_ location: KieztagLocation) -> Double {
            haversineKm(origin.latitude, origin.longitude, location.latitude, location.longitude)
        }
        located.sort { km($0.1) < km($1.1) }

        let checked = located.prefix(check).map { kieztag, location in
            KieztagResult(
                kieztag: kieztag, location: location, km: km(location),
                journey: journeys[JourneyKey(origin: origin, kieztag: kieztag.id)] ?? .loading, now: now
            )
        }
        .sorted { a, b in
            switch (a.minutes, b.minutes) {
            case let (x?, y?): (x, a.kieztag.day) < (y, b.kieztag.day)
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): a.km < b.km
            }
        }
        let further = located.dropFirst(check).map { KieztagResult(kieztag: $0.0, location: $0.1, km: km($0.1), journey: nil, now: now) }

        return KieztagResults(
            checked: checked, further: further,
            cancelled: upcoming.filter(\.cancelled), pending: pending, notFound: notFound,
            totalUpcoming: upcoming.count
        )
    }
}

struct KieztagResults {
    /// The nearest `check` located ones, commute checked (or being checked), fastest first.
    let checked: [KieztagResult]
    /// Located but further away, commute not checked; nearest first.
    let further: [KieztagResult]
    let cancelled: [Kieztag]
    /// Not located yet: the geocoder hasn't got to them.
    let pending: [Kieztag]
    /// Looked up, not found.
    let notFound: [Kieztag]
    let totalUpcoming: Int

    var checking: Int { checked.count { $0.journey == .loading } }
    var failedChecks: Int { checked.count { $0.journey == .failed } }
}

struct KieztagResult: Identifiable {
    let kieztag: Kieztag
    let location: KieztagLocation
    let km: Double
    /// nil: not checked (further away).
    let journey: KieztagStore.JourneyState?
    let walkMinutes: Int
    let bikeMinutes: Int
    let isToday: Bool

    var id: String { kieztag.id }

    /// Streets are about 1.3× longer than the straight line.
    private static let detour = 1.3

    init(kieztag: Kieztag, location: KieztagLocation, km: Double, journey: KieztagStore.JourneyState?, now: Date) {
        self.kieztag = kieztag
        self.location = location
        self.km = km
        self.journey = journey
        walkMinutes = Int((km * Self.detour / 4.8 * 60).rounded())
        bikeMinutes = Int((km * Self.detour / 15 * 60).rounded())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Kieztag.berlin
        let today = calendar.dateComponents([.year, .month, .day], from: now)
        isToday = kieztag.day == String(format: "%04d-%02d-%02d", today.year!, today.month!, today.day!)
    }

    var transit: TransitJourney? {
        if case .done(let journey?) = journey { journey } else { nil }
    }

    var transitMinutes: Int? { transit.map { Int($0.minutes.rounded()) } }

    /// Walking counts when it beats the BVG journey (or there's none).
    var isWalk: Bool { transitMinutes.map { walkMinutes < $0 } ?? true }

    /// Best of BVG and walking, once the commute is checked.
    var minutes: Int? {
        guard case .done = journey else { return nil }
        return min(transitMinutes ?? .max, walkMinutes)
    }
}

func haversineKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
    let p1 = lat1 * .pi / 180, p2 = lat2 * .pi / 180
    let dp = p2 - p1, dl = (lon2 - lon1) * .pi / 180
    let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
    return 6371 * 2 * asin(a.squareRoot())
}
