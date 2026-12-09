import Foundation

enum PlayOutcome: String, Codable, CaseIterable, Sendable {
    /// Played to the end.
    case completed
    /// Moved on to another song of the shuffle before the end.
    case skipped
    /// Went back to the previous song.
    case back
    /// Left the shuffle for something else in Spotify.
    case switched
    /// Playback or the session ended mid-song.
    case stopped
    /// Started again from the beginning (previous button after the first seconds, or dragged back to 0:00).
    case restarted

    var label: String {
        switch self {
        case .completed: "Finished"
        case .skipped: "Skipped"
        case .back: "Went back"
        case .switched: "Switched away"
        case .stopped: "Stopped"
        case .restarted: "Restarted"
        }
    }
}

/// How the song in a new sample relates to the one before, as the player sees it in the shuffle order.
enum TrackRelation: Sendable {
    case same, next, previous, outside
}

/// One look at Spotify's player.
struct PlaySample: Sendable {
    var at: Date
    var track: SpotifyTrack?
    var progressMs: Int
    var isPlaying: Bool
}

struct FinishedPlay: Equatable, Sendable {
    var track: SpotifyTrack
    var tag: PlayTag?
    var startedAt: Date
    var endedAt: Date
    /// How far into the song it ended (ms); the skip point for a skip.
    var positionMs: Int
    /// Time actually heard: pauses and jumped-over parts don't count.
    var listenedMs: Int
    var outcome: PlayOutcome
    /// Jumped around inside the song at some point.
    var seeked: Bool
    /// Shelf didn't look for a while (suspended, offline), so times are estimates.
    var approximate: Bool
    /// For a song Shelf never saw (skipped between two looks): it was heard for less than this (ms). 0 when not used.
    var positionBoundMs = 0
}

/// Turns successive player samples into finished plays with exact skip points.
///
/// Samples come every few seconds, but the skip moment doesn't depend on that: when a new song shows up `p` ms in,
/// it started at `sampleTime − p`, so the old song ended then, at `lastProgress + (changeTime − lastSampleTime)`.
struct PlayTracker {
    /// A song ending this close to its end counts as finished. Add Spotify's crossfade length if it's on.
    var completionMarginMs = 5000
    /// A longer gap between samples marks the play as approximate.
    static let maxGap: TimeInterval = 30

    struct Current: Sendable {
        var track: SpotifyTrack
        var tag: PlayTag?
        var startedAt: Date
        var lastAt: Date
        var lastProgress: Int
        var lastPlaying: Bool
        var listenedMs: Int
        var seeked: Bool
        var approximate: Bool
    }

    private(set) var current: Current?

    var currentURI: String? { current?.track.uri }

    mutating func reset() { current = nil }

    /// Feeds one sample; returns the plays it finished (usually none, sometimes one, two when a repeat wraps).
    /// `tag` describes the sample's song, used when it starts a new play.
    mutating func ingest(_ sample: PlaySample, relation: TrackRelation, tag: PlayTag?) -> [FinishedPlay] {
        guard let track = sample.track else { return stop(at: sample.at) }
        guard var c = current else {
            begin(track, tag: tag, sample: sample, startedAt: sample.at.addingTimeInterval(-Double(sample.progressMs) / 1000))
            return []
        }
        let elapsedMs = Self.ms(sample.at.timeIntervalSince(c.lastAt))
        if sample.at.timeIntervalSince(c.lastAt) > Self.maxGap { c.approximate = true }

        if track.uri == c.track.uri {
            let delta = sample.progressMs - c.lastProgress
            let projected = c.lastPlaying ? c.lastProgress + elapsedMs : c.lastProgress
            // Back at the start after reaching the end: the song is on repeat. That's a finished play and a new one.
            if delta < -2000, projected >= c.track.durationMs - completionMarginMs, sample.progressMs <= elapsedMs + 2000 {
                let changeAt = max(c.lastAt, sample.at.addingTimeInterval(-Double(sample.progressMs) / 1000))
                c.listenedMs += max(0, c.track.durationMs - c.lastProgress)
                let done = finish(c, endedAt: changeAt, positionMs: c.track.durationMs, outcome: .completed)
                begin(track, tag: c.tag, sample: sample, startedAt: changeAt)
                return [done]
            }
            // Back to the start mid-song: the song was restarted. That ends this play where it was, and a new one begins.
            // (Dragging back to somewhere in the middle is just a seek, below.)
            if delta < -2000, sample.progressMs <= elapsedMs + 2000, c.lastProgress >= 3000 {
                let changeAt = max(c.lastAt, sample.at.addingTimeInterval(-Double(sample.progressMs) / 1000))
                let endPosition = c.lastPlaying
                    ? min(c.track.durationMs, c.lastProgress + Self.ms(changeAt.timeIntervalSince(c.lastAt)))
                    : c.lastProgress
                c.listenedMs += max(0, endPosition - c.lastProgress)
                let done = finish(c, endedAt: changeAt, positionMs: endPosition, outcome: .restarted)
                begin(track, tag: c.tag, sample: sample, startedAt: changeAt)
                if sample.isPlaying { current?.listenedMs = min(sample.progressMs, Self.ms(sample.at.timeIntervalSince(changeAt))) }
                return [done]
            }
            if delta >= -1500, delta <= elapsedMs + 2500 {
                c.listenedMs += max(0, delta)
            } else {
                c.seeked = true
                if c.lastPlaying && sample.isPlaying { c.listenedMs += elapsedMs }
            }
            c.lastAt = sample.at
            c.lastProgress = sample.progressMs
            c.lastPlaying = sample.isPlaying
            current = c
            return []
        }

        // A different song. It began `progress` ms before this sample (if it's playing); the old one ended then.
        var changeAt = sample.at.addingTimeInterval(-Double(sample.progressMs) / 1000)
        changeAt = min(max(changeAt, c.lastAt), sample.at)
        let endPosition = c.lastPlaying
            ? min(c.track.durationMs, c.lastProgress + Self.ms(changeAt.timeIntervalSince(c.lastAt)))
            : c.lastProgress
        c.listenedMs += max(0, endPosition - c.lastProgress)
        let done = finish(c, endedAt: changeAt, positionMs: endPosition, outcome: outcome(endPosition, of: c.track, relation: relation))
        begin(track, tag: tag, sample: sample, startedAt: changeAt)
        if sample.isPlaying { current?.listenedMs = min(sample.progressMs, Self.ms(sample.at.timeIntervalSince(changeAt))) }
        return [done]
    }

    /// Ends the current play (nothing playing anymore, or the session ends) at `at`.
    mutating func stop(at: Date) -> [FinishedPlay] {
        guard let c = current else { return [] }
        current = nil
        let endPosition = c.lastPlaying
            ? min(c.track.durationMs, c.lastProgress + Self.ms(at.timeIntervalSince(c.lastAt)))
            : c.lastProgress
        var play = c
        play.listenedMs += max(0, endPosition - c.lastProgress)
        if at.timeIntervalSince(c.lastAt) > Self.maxGap { play.approximate = true }
        let finished = endPosition >= c.track.durationMs - completionMarginMs
        // A finished song ended when it ran out, not when Shelf noticed.
        let endedAt = finished && c.lastPlaying
            ? min(at, c.lastAt.addingTimeInterval(Double(c.track.durationMs - c.lastProgress) / 1000))
            : at
        return [self.finish(play, endedAt: endedAt, positionMs: endPosition, outcome: finished ? .completed : .stopped)]
    }

    private func outcome(_ position: Int, of track: SpotifyTrack, relation: TrackRelation) -> PlayOutcome {
        if position >= track.durationMs - completionMarginMs { return .completed }
        switch relation {
        case .previous: return .back
        case .outside: return .switched
        case .next, .same: return .skipped
        }
    }

    private mutating func begin(_ track: SpotifyTrack, tag: PlayTag?, sample: PlaySample, startedAt: Date) {
        current = Current(
            track: track, tag: tag, startedAt: startedAt, lastAt: sample.at, lastProgress: sample.progressMs,
            lastPlaying: sample.isPlaying, listenedMs: 0, seeked: false, approximate: false
        )
    }

    private func finish(_ c: Current, endedAt: Date, positionMs: Int, outcome: PlayOutcome) -> FinishedPlay {
        FinishedPlay(
            track: c.track, tag: c.tag, startedAt: c.startedAt, endedAt: endedAt, positionMs: positionMs,
            listenedMs: c.listenedMs, outcome: outcome, seeked: c.seeked, approximate: c.approximate
        )
    }

    static func ms(_ seconds: TimeInterval) -> Int { Int((seconds * 1000).rounded()) }
}
