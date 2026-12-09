import Foundation

/// One person's start: what they typed, and the suggestion they picked, if any.
struct MeetStart: Identifiable, Hashable, Codable {
    var id = UUID()
    var text = ""
    var place: TransitPlace?
}

/// What the user asked for; hashable so it can drive navigation to the results screen.
struct MeetRequest: Hashable {
    var people: [MeetStart]
    var departure: Date
    var radius: Int
    var results: Int
}

/// Real journey times from every person to one candidate stop.
struct MeetScore: Identifiable {
    let stop: Stop
    let minutes: [Double]
    var id: String { stop.id }
    var worst: Double { minutes.max() ?? 0 }
    var total: Double { minutes.reduce(0, +) }
}

struct StrategyOutcome: Identifiable {
    let name: String
    let summary: String
    /// Candidates that everyone can reach.
    var scoredCount = 0
    var best: MeetScore?
    /// Its best stop isn't among the top `MeetSearch.shownCount`, so scoring didn't finish it.
    var missedTop = false
    var error: String?
    var id: String { name }
}

/// Runs every strategy on the same starts and scores the union of their candidates once,
/// so each (person, stop) journey is fetched a single time however many strategies nominate the stop.
@MainActor @Observable
final class MeetSearch {
    enum Phase {
        case resolving
        case collecting
        case scoring(done: Int, total: Int)
        case finished
        case failed(String)
    }

    private(set) var phase = Phase.resolving
    private(set) var starts: [Stop] = []
    /// All reachable candidates, fairest first: lowest worst-case time, then lowest total.
    private(set) var ranked: [MeetScore] = []
    private(set) var outcomes: [StrategyOutcome] = []
    /// Journey requests that failed even after retries (as opposed to "no connection"); their stops are missing.
    private(set) var failedRequests = 0

    /// How many of the best stops are shown. Scoring stops early on stops that can't make this list.
    static let shownCount = 5

    private let client = BVGClient()
    private static let concurrentRequests = 8

    func run(_ request: MeetRequest) async {
        let client = client
        do {
            phase = .resolving
            starts = try await withThrowingTaskGroup(of: (Int, Stop).self) { group in
                for (i, person) in request.people.enumerated() {
                    group.addTask {
                        // A picked suggestion is exact; plain text falls back to the best match.
                        let stop = if let place = person.place {
                            try await client.stop(for: place)
                        } else {
                            try await client.resolve(person.text)
                        }
                        return (i, stop)
                    }
                }
                var resolved: [Int: Stop] = [:]
                for try await (i, stop) in group { resolved[i] = stop }
                return request.people.indices.map { resolved[$0]! }
            }
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }

        phase = .collecting
        let starts = starts
        let startIDs = Set(starts.map(\.id))
        let strategies = MeetingStrategies.all
        let nominated = await withTaskGroup(of: (Int, Result<[Stop], any Error>).self) { group in
            for (i, strategy) in strategies.enumerated() {
                group.addTask {
                    do {
                        return (i, .success(try await strategy.candidates(for: starts, radius: request.radius, results: request.results, client: client)))
                    } catch {
                        return (i, .failure(error))
                    }
                }
            }
            var byIndex: [Int: Result<[Stop], any Error>] = [:]
            for await (i, result) in group { byIndex[i] = result }
            return strategies.indices.map { byIndex[$0]! }
        }
        if Task.isCancelled { return }

        // Platforms of one station share its name ("U Mehringdamm"), so each station is scored once,
        // through the platform serving the most transport modes.
        var candidates: [Stop] = []
        var indexByName: [String: Int] = [:]
        for case .success(let stops) in nominated {
            for stop in stops where !startIDs.contains(stop.id) {
                if let i = indexByName[stop.name] {
                    if stop.hubScore > candidates[i].hubScore { candidates[i] = stop }
                } else {
                    indexByName[stop.name] = candidates.count
                    candidates.append(stop)
                }
            }
        }

        let (scores, prunedNames) = await score(candidates, departure: request.departure)
        if Task.isCancelled { return }
        let scoreByName = Dictionary(uniqueKeysWithValues: scores.map { ($0.stop.name, $0) })

        ranked = scores.sorted(by: Self.fairer)
        // Stops that couldn't make the top list weren't finished, so a strategy's best is only certain
        // if it's at least as fair as the last stop shown.
        let cutoff = ranked.count >= Self.shownCount ? ranked[Self.shownCount - 1].worst : .infinity
        outcomes = zip(strategies, nominated).map { strategy, result in
            var outcome = StrategyOutcome(name: strategy.name, summary: strategy.summary)
            switch result {
            case .success(let stops):
                let names = Set(stops.map(\.name))
                let scored = names.compactMap { scoreByName[$0] }
                outcome.scoredCount = scored.count
                if let best = scored.min(by: Self.fairer), best.worst <= cutoff {
                    outcome.best = best
                } else {
                    outcome.missedTop = !scored.isEmpty || !names.isDisjoint(with: prunedNames)
                }
            case .failure(let error):
                outcome.error = error.localizedDescription
            }
            return outcome
        }
        phase = ranked.isEmpty ? .failed("No stop is reachable by everyone.") : .finished
    }

    static func fairer(_ a: MeetScore, _ b: MeetScore) -> Bool {
        (a.worst, a.total) < (b.worst, b.total)
    }

    /// Journey time from every start to every candidate, a few requests at a time.
    /// Candidates someone can't reach (or whose request failed) are left out. So are candidates that can't make
    /// the top `shownCount`: once that many are fully scored, a stop where one trip is already longer than the
    /// slowest of them can't beat any, so its remaining trips aren't fetched. Returns the names of those.
    private func score(_ candidates: [Stop], departure: Date) async -> (scores: [MeetScore], pruned: Set<String>) {
        let client = client
        let startIDs = starts.map(\.id)
        // Likely winners first (shortest longest straight-line distance), so the cutoff tightens early.
        let spreads = candidates.map(spread)
        let order = candidates.indices.sorted { spreads[$0] < spreads[$1] }
        let pairs = order.flatMap { c in startIDs.indices.map { (c, $0) } }
        var matrix = Array(repeating: Array(repeating: Double?.none, count: startIDs.count), count: candidates.count)
        var unreachable: Set<Int> = []
        var pruned: Set<Int> = []
        /// Worst trip of each fully scored candidate, ascending.
        var completeWorsts: [Double] = []
        let shownCount = Self.shownCount
        phase = .scoring(done: 0, total: pairs.count)

        await withTaskGroup(of: (Int, Int, Result<Double?, any Error>).self) { group in
            var next = 0
            var done = 0

            /// Whether candidate `c` is out of the running; marks it pruned if a trip so far exceeds the cutoff.
            func isOut(_ c: Int) -> Bool {
                if unreachable.contains(c) || pruned.contains(c) { return true }
                let cutoff = completeWorsts.count >= shownCount ? completeWorsts[shownCount - 1] : .infinity
                guard (matrix[c].compactMap(\.self).max() ?? 0) > cutoff else { return false }
                pruned.insert(c)
                return true
            }

            func enqueue() {
                // Skipped requests count as done, so the progress bar still fills up.
                while next < pairs.count, isOut(pairs[next].0) {
                    next += 1
                    done += 1
                }
                guard next < pairs.count else { return }
                let (c, p) = pairs[next]
                let from = startIDs[p], to = candidates[c].id
                group.addTask {
                    do {
                        return (c, p, .success(try await client.journeyMinutes(from: from, to: to, departure: departure)))
                    } catch {
                        return (c, p, .failure(error))
                    }
                }
                next += 1
            }
            for _ in 0..<Self.concurrentRequests { enqueue() }

            for await (c, p, result) in group {
                done += 1
                switch result {
                case .success(let minutes?):
                    matrix[c][p] = minutes
                    if !isOut(c), matrix[c].allSatisfy({ $0 != nil }) {
                        let worst = matrix[c].compactMap(\.self).max()!
                        completeWorsts.insert(worst, at: completeWorsts.firstIndex { $0 > worst } ?? completeWorsts.count)
                    }
                case .success(nil):
                    // Someone can't get there, so the rest of its trips don't matter.
                    unreachable.insert(c)
                case .failure:
                    unreachable.insert(c)
                    if !Task.isCancelled { failedRequests += 1 }
                }
                phase = .scoring(done: done, total: pairs.count)
                enqueue()
            }
        }

        let scores = candidates.indices.compactMap { c -> MeetScore? in
            guard !pruned.contains(c) else { return nil }
            let row = matrix[c].compactMap(\.self)
            return row.count == startIDs.count ? MeetScore(stop: candidates[c], minutes: row) : nil
        }
        return (scores, Set(pruned.map { candidates[$0].name }))
    }

    /// Straight-line distance to the farthest start, in rough degrees (longitude scaled for Berlin's latitude).
    private func spread(_ stop: Stop) -> Double {
        starts.map { hypot($0.latitude - stop.latitude, ($0.longitude - stop.longitude) * 0.61) }.max() ?? 0
    }
}
