import Foundation
import SwiftData

/// One song played during a Shelf shuffle session. Raw positions are stored, so outcomes can be re-derived later
/// (e.g. with a different "finished" margin).
@Model
final class SpotifyPlay {
    var trackURI: String
    var trackName: String
    /// First artist, for per-artist stats.
    var artist: String
    var artists: String
    var album: String
    var durationMs: Int
    var sourceID: String
    var sourceName: String
    var startedAt: Date
    var endedAt: Date
    var positionMs: Int
    var listenedMs: Int
    var outcomeRaw: String
    /// 0-based place in the shuffle order, −1 if unknown.
    var shuffleIndex: Int
    var pass: Int
    var sourceSize: Int
    var seeked: Bool
    var approximate: Bool
    /// Skipped between two looks: heard for less than this (ms). 0 when the position is measured.
    var positionBoundMs: Int = 0

    init(_ play: FinishedPlay, source: SpotifySource) {
        trackURI = play.track.uri
        trackName = play.track.name
        artist = play.track.artists.first ?? ""
        artists = play.track.artistLine
        album = play.track.album
        durationMs = play.track.durationMs
        sourceID = source.id
        sourceName = source.name
        startedAt = play.startedAt
        endedAt = play.endedAt
        positionMs = play.positionMs
        listenedMs = play.listenedMs
        outcomeRaw = play.outcome.rawValue
        shuffleIndex = play.tag?.index ?? -1
        pass = play.tag?.pass ?? 0
        sourceSize = play.tag?.sourceSize ?? 0
        seeked = play.seeked
        approximate = play.approximate
        positionBoundMs = play.positionBoundMs
    }

    /// "0:07", "≈ 0:07", or "under 0:01" for a song skipped between two looks.
    var skipPointText: String {
        if positionBoundMs > 0 { return "under " + SpotifyFormat.time(positionBoundMs + 999) }
        return (approximate ? "≈ " : "") + SpotifyFormat.time(positionMs)
    }

    var outcome: PlayOutcome { PlayOutcome(rawValue: outcomeRaw) ?? .stopped }

    var record: PlayRecord {
        PlayRecord(uri: trackURI, name: trackName, artist: artist, outcome: outcome,
                   positionMs: positionMs, durationMs: durationMs, listenedMs: listenedMs)
    }

    static let csvHeader = "started_at,ended_at,track,artists,album,track_uri,source,outcome,position_s,duration_s,listened_s,shuffle_index,pass,source_size,seeked,approximate,heard_under_s"

    var csvRow: String {
        let iso = ISO8601DateFormatter()
        func quote(_ s: String) -> String { "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\"" }
        func seconds(_ ms: Int) -> String { String(format: "%.1f", Double(ms) / 1000) }
        return [
            iso.string(from: startedAt), iso.string(from: endedAt), quote(trackName), quote(artists), quote(album), trackURI,
            quote(sourceName), outcomeRaw, seconds(positionMs), seconds(durationMs), seconds(listenedMs),
            String(shuffleIndex), String(pass), String(sourceSize), seeked ? "1" : "0", approximate ? "1" : "0",
            positionBoundMs > 0 ? seconds(positionBoundMs) : "",
        ].joined(separator: ",")
    }
}

/// The parts of a play the stats need, so they can be tested without SwiftData.
struct PlayRecord: Sendable {
    var uri: String
    var name: String
    var artist: String
    var outcome: PlayOutcome
    var positionMs: Int
    var durationMs: Int
    var listenedMs: Int
}

/// Skip statistics. Only finished and skipped plays decide a skip rate; going back, switching away and stopping don't.
struct SpotifyStats {
    struct Row: Identifiable, Equatable {
        var id: String
        var title: String
        var subtitle: String
        var plays = 0
        var skips = 0
        var skipPositions: [Int] = []
        var skipRate: Double { plays == 0 ? 0 : Double(skips) / Double(plays) }
        /// Median skip point in seconds.
        var typicalSkipSeconds: Int? {
            guard !skipPositions.isEmpty else { return nil }
            return skipPositions.sorted()[skipPositions.count / 2] / 1000
        }
    }

    struct Bucket: Identifiable, Equatable {
        var id: String { label }
        var label: String
        var count: Int
    }

    static let bucketEdges: [(label: String, upToSeconds: Int)] = [
        ("< 10 s", 10), ("10–30 s", 30), ("30–60 s", 60), ("1–2 min", 120), ("2 min +", .max),
    ]

    var plays = 0
    var skips = 0
    var listenedMs = 0
    var songs: [Row] = []
    var artists: [Row] = []
    var skipTiming: [Bucket] = []
    /// Skip points as a share of the song (0–1), for the "how far in" chart.
    var skipFractions: [Double] = []

    var skipRate: Double { plays == 0 ? 0 : Double(skips) / Double(plays) }

    init(_ records: [PlayRecord]) {
        var songRows: [String: Row] = [:]
        var artistRows: [String: Row] = [:]
        var buckets = Array(repeating: 0, count: Self.bucketEdges.count)
        for record in records {
            listenedMs += record.listenedMs
            guard record.outcome == .completed || record.outcome == .skipped else { continue }
            let skipped = record.outcome == .skipped
            plays += 1
            songRows[record.uri, default: Row(id: record.uri, title: record.name, subtitle: record.artist)].add(skipped, record.positionMs)
            artistRows[record.artist, default: Row(id: record.artist, title: record.artist, subtitle: "")].add(skipped, record.positionMs)
            if skipped {
                skips += 1
                let seconds = record.positionMs / 1000
                buckets[Self.bucketEdges.firstIndex { seconds < $0.upToSeconds } ?? buckets.count - 1] += 1
                if record.durationMs > 0 { skipFractions.append(min(1, Double(record.positionMs) / Double(record.durationMs))) }
            }
        }
        songs = Array(songRows.values)
        artists = Array(artistRows.values)
        skipTiming = zip(Self.bucketEdges, buckets).map { Bucket(label: $0.label, count: $1) }
    }

    /// Rows heard at least `minPlays` times with a skip, most skips first (then highest rate).
    func mostSkipped(_ rows: [Row], minPlays: Int, limit: Int = 10) -> [Row] {
        Array(rows.filter { $0.plays >= minPlays && $0.skips > 0 }
            .sorted { ($0.skips, $0.skipRate, $1.title) > ($1.skips, $1.skipRate, $0.title) }
            .prefix(limit))
    }

    /// Played through every time, at least `minPlays` times.
    func neverSkipped(minPlays: Int, limit: Int = 10) -> [Row] {
        Array(songs.filter { $0.plays >= minPlays && $0.skips == 0 }
            .sorted { ($0.plays, $1.title) > ($1.plays, $0.title) }
            .prefix(limit))
    }
}

private extension SpotifyStats.Row {
    mutating func add(_ skipped: Bool, _ positionMs: Int) {
        plays += 1
        if skipped {
            skips += 1
            skipPositions.append(positionMs)
        }
    }
}
