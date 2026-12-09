import Foundation

/// Matches cinema listings to watchlist films by fuzzy title. A port of `programming/cinema_oldmovies/backend/match.py`;
/// given the same feed and watchlist, both produce the same matches.
enum TitleMatcher {
    struct Match {
        var movieIndex: Int
        var watchlistIndex: Int
        var score: Double
        /// The listing has no year, so the watchlist film's year was used for the age check.
        /// A same-titled remake could slip through.
        var yearUnverified: Bool
    }

    static let threshold = 87.0
    static let minAgeMonths = 6

    /// True if a film from `year` is provably more than `minAgeMonths` old. The feed only has years, not release dates,
    /// so a year counts once all of it is that old: until July, last year's films don't count yet.
    /// That can leave out some early-in-the-year films, but never lets a recent one in.
    static func isOld(_ year: Int?, today: Date) -> Bool {
        guard let year else { return false }
        let now = Calendar.current.dateComponents([.year, .month], from: today)
        var cutoff = now.year! - 1
        if now.month! <= minAgeMonths { cutoff -= 1 }
        return year <= cutoff
    }

    /// Listings worth matching against the watchlist: provably old ones, plus films without a year
    /// (whose age is checked against the watchlist year instead). Year-less special programmes are skipped,
    /// since a title-only match on a concert or shorts night is mostly noise.
    static func isCandidate(_ movie: FeedMovie, today: Date) -> Bool {
        isOld(movie.year, today: today) || (movie.year == nil && (movie.kind ?? "film") == "film")
    }

    /// Best watchlist match for each of `indices` in `movies` that scores at least `threshold`, best first.
    /// With `requireOld`, a year-less listing only matches if the watchlist film is old.
    static func matches(
        _ indices: [Int], in movies: [FeedMovie], watchlist: [WatchlistFilm], requireOld: Bool = true, today: Date
    ) -> [Match] {
        let watchlistKeys = watchlist.map { Key(normalize($0.title)) }

        var matches: [Match] = []
        for index in indices {
            let movie = movies[index]
            let candidates = titles(of: movie).map { Key.scalars(normalize($0)) }
            guard !candidates.isEmpty else { continue }

            var best = (score: 0.0, watchlistIndex: -1)
            for (filmIndex, film) in watchlist.enumerated() where !watchlistKeys[filmIndex].isEmpty {
                for candidate in candidates {
                    // Titles too different in length can't reach the threshold even with the year bonus;
                    // skipping them avoids most of the work without changing any result.
                    let shorter = min(candidate.count, watchlistKeys[filmIndex].count)
                    let total = candidate.count + watchlistKeys[filmIndex].count
                    if total > 0, 200 * Double(shorter) / Double(total) + 3 < threshold { continue }

                    var score = watchlistKeys[filmIndex].ratio(to: candidate)
                    // Year as tiebreaker, when both are known.
                    if let year = movie.year, let filmYear = film.year {
                        if year == filmYear {
                            score += 3
                        } else if abs(year - filmYear) > 1 {
                            score -= 10
                        }
                    }
                    if score > best.score { best = (score, filmIndex) }
                }
            }

            guard best.score >= threshold, best.watchlistIndex >= 0 else { continue }
            let yearUnverified = movie.year == nil
            if requireOld, yearUnverified, !isOld(watchlist[best.watchlistIndex].year, today: today) { continue }
            matches.append(Match(movieIndex: index, watchlistIndex: best.watchlistIndex, score: best.score, yearUnverified: yearUnverified))
        }
        // Stable, like Python's sort.
        return matches.enumerated()
            .sorted { ($0.element.score, -$0.offset) > ($1.element.score, -$1.offset) }
            .map(\.element)
    }

    /// Lowercase, without a source count suffix ("Burning (4)"), punctuation, a leading article or extra spaces.
    static func normalize(_ title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Up to 3 digits, so a real "(1999)" stays.
        text = text.replacing(/\s*\(\d{1,3}\)$/, with: "").lowercased()
        // Per Unicode scalar, like Python: a combining accent counts as punctuation.
        text = text.replacing(/[^\w\s]/.matchingSemantics(.unicodeScalar), with: "")
        text = text.replacing(/^(the|a|an)\s+/, with: "")
        return text.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func titles(of movie: FeedMovie) -> [String] {
        [movie.title, movie.altTitle, movie.originalTitle].compactMap { $0?.isEmpty == false ? $0 : nil }
            + (movie.alternativeTitles ?? []).filter { !$0.isEmpty }
    }

    /// A watchlist title prepared for comparing against many listing titles, like rapidfuzz's `token_sort_ratio`.
    private struct Key {
        let scalars: [UInt32]
        /// For titles up to 64 scalars: bit i of a character's mask is set if `scalars[i]` is that character.
        private var asciiMasks: [UInt64] = []
        private var otherMasks: [UInt32: UInt64] = [:]

        init(_ normalized: String) {
            scalars = Self.scalars(normalized)
            guard scalars.count <= 64 else { return }
            asciiMasks = Array(repeating: 0, count: 128)
            for (i, scalar) in scalars.enumerated() {
                if scalar < 128 { asciiMasks[Int(scalar)] |= 1 << i } else { otherMasks[scalar, default: 0] |= 1 << i }
            }
        }

        var count: Int { scalars.count }
        var isEmpty: Bool { scalars.isEmpty }

        /// Words sorted, as Unicode scalars, so word order doesn't matter.
        static func scalars(_ normalized: String) -> [UInt32] {
            let words = normalized.split(separator: " ").map { $0.unicodeScalars.map(\.value) }
            return Array(words.sorted { $0.lexicographicallyPrecedes($1) }.joined(separator: [32]))
        }

        /// rapidfuzz's `fuzz.ratio`: 100 × (1 − insertions and deletions needed / total length).
        func ratio(to other: [UInt32]) -> Double {
            let total = count + other.count
            guard total > 0 else { return 100 }
            let distance = total - 2 * commonSubsequenceLength(with: other)
            return 100 * (1 - Double(distance) / Double(total))
        }

        private func commonSubsequenceLength(with other: [UInt32]) -> Int {
            guard !scalars.isEmpty, !other.isEmpty else { return 0 }
            guard scalars.count <= 64 else { return Self.commonSubsequenceLength(scalars, other) }
            // Bit-parallel (Hyyrö 2004): one word operation per character instead of a row of the table.
            var row = UInt64.max
            for scalar in other {
                let mask = scalar < 128 ? asciiMasks[Int(scalar)] : otherMasks[scalar] ?? 0
                let matches = row & mask
                row = (row &+ matches) | (row & ~mask)
            }
            let used: UInt64 = scalars.count == 64 ? .max : (1 << scalars.count) - 1
            return (~row & used).nonzeroBitCount
        }

        private static func commonSubsequenceLength(_ a: [UInt32], _ b: [UInt32]) -> Int {
            var row = [Int](repeating: 0, count: b.count + 1)
            for x in a {
                var diagonal = 0
                for j in b.indices {
                    let above = row[j + 1]
                    row[j + 1] = x == b[j] ? diagonal + 1 : max(above, row[j])
                    diagonal = above
                }
            }
            return row[b.count]
        }
    }
}
