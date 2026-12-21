import Foundation
import Testing
@testable import Shelf

private struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {  // SplitMix64
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private func song(_ id: String, _ seconds: Int = 200, artist: String = "Artist") -> SpotifyTrack {
    SpotifyTrack(uri: "spotify:track:\(id)", name: id, durationMs: seconds * 1000, artists: [artist], album: "Album")
}

private let t0 = Date(timeIntervalSince1970: 1_796_810_400)

private func sample(_ t: Double, _ track: SpotifyTrack?, _ progress: Double, playing: Bool = true) -> PlaySample {
    PlaySample(at: t0.addingTimeInterval(t), track: track, progressMs: Int(progress * 1000), isPlaying: playing)
}

@Suite("Spotify play tracking")
struct SpotifyTrackerTests {
    let a = song("A"), b = song("B"), c = song("C")

    @Test func skipPointIsExactWhateverThePollTiming() {
        var tracker = PlayTracker()
        #expect(tracker.ingest(sample(0, a, 0), relation: .next, tag: nil).isEmpty)
        #expect(tracker.ingest(sample(5, a, 5), relation: .same, tag: nil).isEmpty)
        // Skipped at 7.0 s into A; Shelf only looks at t = 10, when B is 3 s in.
        let done = tracker.ingest(sample(10, b, 3), relation: .next, tag: nil)
        #expect(done.count == 1)
        #expect(done[0].track == a)
        #expect(done[0].outcome == .skipped)
        #expect(done[0].positionMs == 7000)
        #expect(done[0].listenedMs == 7000)
        #expect(done[0].endedAt == t0.addingTimeInterval(7))
        #expect(tracker.current?.startedAt == t0.addingTimeInterval(7))
    }

    @Test func playingToTheEndIsFinished() {
        var tracker = PlayTracker()
        _ = tracker.ingest(sample(0, a, 0), relation: .next, tag: nil)
        _ = tracker.ingest(sample(198, a, 198), relation: .same, tag: nil)
        let done = tracker.ingest(sample(201, b, 1), relation: .next, tag: nil)
        #expect(done.first?.outcome == .completed)
        #expect(done.first?.positionMs == 200_000)
    }

    @Test func crossfadeMarginCountsEarlyHandOverAsFinished() {
        var tracker = PlayTracker()
        tracker.completionMarginMs = 5000 + 8000
        _ = tracker.ingest(sample(0, a, 0), relation: .next, tag: nil)
        _ = tracker.ingest(sample(190, a, 190), relation: .same, tag: nil)
        let done = tracker.ingest(sample(193, b, 1), relation: .next, tag: nil)  // A made way at 192 s
        #expect(done.first?.outcome == .completed)
    }

    @Test func pausesDontCountAsListening() {
        var tracker = PlayTracker()
        _ = tracker.ingest(sample(0, a, 0), relation: .next, tag: nil)
        _ = tracker.ingest(sample(10, a, 10, playing: false), relation: .same, tag: nil)
        _ = tracker.ingest(sample(600, a, 10, playing: false), relation: .same, tag: nil)  // paused for ages
        _ = tracker.ingest(sample(605, a, 15), relation: .same, tag: nil)
        let done = tracker.ingest(sample(610, b, 2), relation: .next, tag: nil)
        #expect(done.first?.outcome == .skipped)
        #expect(done.first?.positionMs == 18_000)
        #expect(done.first?.listenedMs == 18_000)
        #expect(done.first?.seeked == false)
    }

    @Test func skippingWhilePausedEndsAtThePausePoint() {
        var tracker = PlayTracker()
        _ = tracker.ingest(sample(0, a, 0), relation: .next, tag: nil)
        _ = tracker.ingest(sample(20, a, 20, playing: false), relation: .same, tag: nil)
        let done = tracker.ingest(sample(25, b, 0, playing: false), relation: .next, tag: nil)
        #expect(done.first?.positionMs == 20_000)
        #expect(done.first?.outcome == .skipped)
    }

    @Test func previousAndOutsideAreNotSkips() {
        var tracker = PlayTracker()
        _ = tracker.ingest(sample(0, b, 0), relation: .next, tag: nil)
        #expect(tracker.ingest(sample(5, a, 1), relation: .previous, tag: nil).first?.outcome == .back)
        #expect(tracker.ingest(sample(10, c, 1), relation: .outside, tag: nil).first?.outcome == .switched)
    }

    @Test func seekingIsFlagged() {
        var tracker = PlayTracker()
        _ = tracker.ingest(sample(0, a, 0), relation: .next, tag: nil)
        _ = tracker.ingest(sample(5, a, 60), relation: .same, tag: nil)  // jumped ahead
        let done = tracker.ingest(sample(10, b, 1), relation: .next, tag: nil)
        #expect(done.first?.seeked == true)
        #expect(done.first?.positionMs == 64_000)
    }

    @Test func restartingMidSongEndsThePlayAndStartsANewOne() {
        var tracker = PlayTracker()
        _ = tracker.ingest(sample(0, a, 0), relation: .next, tag: nil)
        _ = tracker.ingest(sample(44, a, 44), relation: .same, tag: nil)
        // Restarted at 45 s; Shelf looks at 46 s, 1 s into the new start.
        let done = tracker.ingest(sample(46, a, 1), relation: .same, tag: nil)
        #expect(done.count == 1)
        #expect(done.first?.outcome == .restarted)
        #expect(done.first?.positionMs == 45_000)
        #expect(done.first?.listenedMs == 45_000)
        #expect(tracker.current?.startedAt == t0.addingTimeInterval(45))
        // The new play then ends on its own terms.
        let next = tracker.ingest(sample(50, b, 1), relation: .next, tag: nil)
        #expect(next.first?.outcome == .skipped)
        #expect(next.first?.positionMs == 4000)
        #expect(next.first?.listenedMs == 4000)
    }

    @Test func draggingBackToTheMiddleIsASeekNotARestart() {
        var tracker = PlayTracker()
        _ = tracker.ingest(sample(0, a, 0), relation: .next, tag: nil)
        _ = tracker.ingest(sample(90, a, 90), relation: .same, tag: nil)
        #expect(tracker.ingest(sample(93, a, 30), relation: .same, tag: nil).isEmpty)
        #expect(tracker.current?.seeked == true)
    }

    @Test func restartRightAtTheStartIsIgnored() {
        var tracker = PlayTracker()
        _ = tracker.ingest(sample(0, a, 0), relation: .next, tag: nil)
        _ = tracker.ingest(sample(2, a, 2), relation: .same, tag: nil)
        #expect(tracker.ingest(sample(3, a, 0.5), relation: .same, tag: nil).isEmpty)  // under 3 s in: nothing to log
    }

    @Test func repeatOneLogsEachTime() {
        var tracker = PlayTracker()
        _ = tracker.ingest(sample(0, a, 0), relation: .next, tag: nil)
        _ = tracker.ingest(sample(198, a, 198), relation: .same, tag: nil)
        let done = tracker.ingest(sample(203, a, 3), relation: .same, tag: nil)
        #expect(done.first?.outcome == .completed)
        #expect(tracker.current?.startedAt == t0.addingTimeInterval(200))
    }

    @Test func stopMidSongAndGapsAreMarked() {
        var tracker = PlayTracker()
        _ = tracker.ingest(sample(0, a, 0), relation: .next, tag: nil)
        let stopped = tracker.stop(at: t0.addingTimeInterval(12))
        #expect(stopped.first?.outcome == .stopped)
        #expect(stopped.first?.positionMs == 12_000)
        #expect(stopped.first?.approximate == false)

        _ = tracker.ingest(sample(100, a, 0), relation: .next, tag: nil)
        let late = tracker.ingest(sample(200, b, 10), relation: .next, tag: nil)  // Shelf was away 100 s
        #expect(late.first?.approximate == true)
        #expect(late.first?.positionMs == 90_000)
    }

    @Test func nothingPlayingEndsThePlay() {
        var tracker = PlayTracker()
        _ = tracker.ingest(sample(0, a, 0), relation: .next, tag: nil)
        let done = tracker.ingest(sample(30, nil, 0), relation: .outside, tag: nil)
        #expect(done.first?.outcome == .stopped)
        #expect(tracker.current == nil)
    }
}

@Suite("Spotify shuffle order")
struct ShuffleQueueTests {
    private let uris = (0..<20).map { "spotify:track:\($0)" }

    @Test func orderIsAPermutationWithoutRepeats() {
        var rng = SeededRNG(state: 1)
        let queue = ShuffleQueue(sourceID: "p", uris: uris + uris.prefix(3), using: &rng)
        #expect(queue.count == 20)
        #expect(Set(queue.order) == Set(uris))
        #expect(queue.order != uris)
    }

    @Test func everyOrderIsEquallyLikely() {
        // 3 songs → 6 orders; each should come up about 1/6 of the time.
        var rng = SeededRNG(state: 7)
        var counts: [[String]: Int] = [:]
        for _ in 0..<6000 { counts[ShuffleQueue(sourceID: "p", uris: ["a", "b", "c"], using: &rng).order, default: 0] += 1 }
        #expect(counts.count == 6)
        #expect(counts.values.allSatisfy { (850...1150).contains($0) })
    }

    @Test func lookaheadDrawsTheNextPassAndRollsOver() {
        var rng = SeededRNG(state: 2)
        var queue = ShuffleQueue(sourceID: "p", uris: uris, using: &rng)
        let next = queue.uri(at: 20, using: &rng)
        #expect(next != nil)
        #expect(queue.upcoming?.count == 20)
        #expect(queue.tag(for: 20) == PlayTag(index: 0, pass: 2, sourceSize: 20))
        let upcoming = queue.upcoming!
        #expect(queue.moveTo(20) == 20)
        #expect(queue.order == upcoming)
        #expect(queue.pass == 2)
        #expect(queue.position == 0)
    }

    @Test func indexPrefersTheNearestPass() {
        var rng = SeededRNG(state: 3)
        var queue = ShuffleQueue(sourceID: "p", uris: uris, using: &rng)
        _ = queue.uri(at: 25, using: &rng)
        let song = queue.order[18]
        #expect(queue.index(of: song, near: 19) == 18)
        let early = queue.upcoming![1]
        #expect(queue.index(of: early, near: 21) == 21)
        #expect(queue.index(of: "spotify:track:nope", near: 0) == nil)
    }

    @Test func reconcileKeepsPlayedSongsPlayedAndGivesNewOnesATurn() {
        var rng = SeededRNG(state: 4)
        var queue = ShuffleQueue(sourceID: "p", uris: uris, using: &rng)
        queue.position = 10
        let played = Array(queue.order.prefix(10))
        let removedPlayed = played[0], removedUnplayed = queue.order[15]
        let fresh = uris.filter { $0 != removedPlayed && $0 != removedUnplayed } + ["new1", "new2"]
        queue.reconcile(with: fresh, using: &rng)
        #expect(queue.position == 9)
        #expect(Array(queue.order.prefix(9)) == Array(played.dropFirst()))
        #expect(Set(queue.order) == Set(fresh))
        #expect(queue.order.firstIndex(of: "new1")! >= 9)
        #expect(queue.order.firstIndex(of: "new2")! >= 9)
    }

    @Test func shuffleRestKeepsPlayedSongsAndRedrawsTheRest() {
        var rng = SeededRNG(state: 6)
        var queue = ShuffleQueue(sourceID: "p", uris: uris, using: &rng)
        queue.position = 5
        let before = queue.order
        _ = queue.uri(at: queue.count, using: &rng)  // next pass drawn by lookahead
        queue.shuffleRest(using: &rng)
        #expect(queue.position == 5)
        #expect(queue.pass == 1)
        #expect(Array(queue.order.prefix(5)) == Array(before.prefix(5)))
        #expect(Set(queue.order.dropFirst(5)) == Set(before.dropFirst(5)))
        #expect(queue.order != before)
        #expect(queue.upcoming == nil)
    }

    @Test func finishedPassStartsANewOne() {
        var rng = SeededRNG(state: 5)
        var queue = ShuffleQueue(sourceID: "p", uris: uris, using: &rng)
        queue.position = 20
        queue.finishPassIfNeeded(using: &rng)
        #expect(queue.position == 0)
        #expect(queue.pass == 2)
        #expect(Set(queue.order) == Set(uris))
    }
}

@Suite("Spotify session matching")
@MainActor
struct SpotifyMatchTests {
    private var queue: ShuffleQueue {
        var rng = SeededRNG(state: 9)
        var queue = ShuffleQueue(sourceID: "p", uris: (0..<400).map { "spotify:track:\($0)" }, using: &rng)
        queue.position = 50
        return queue
    }

    private func match(_ uri: String, current: Int?, context: String? = nil, sameSong: Bool = false) -> (Int?, TrackRelation) {
        let result = SpotifyPlayer.match(uri, queue: queue, currentIndex: current, currentIsShuffle: true, sameSong: sameSong,
                                         sent: 50..<100, context: context, contextAtStart: nil)
        return (result.index, result.relation)
    }

    @Test func aPlaylistSongShelfDidntSendIsNotTheShuffle() {
        // What happened on the phone: Spotify resumed a song that's in the playlist but far outside the songs Shelf sent.
        let unsent = queue.order[350]
        #expect(match(unsent, current: nil) == (nil, .next))
    }

    @Test func sentSongsMoveForwardOrBack() {
        #expect(match(queue.order[51], current: 50) == (51, .next))
        #expect(match(queue.order[55], current: 50) == (55, .next))
        #expect(match(queue.order[50], current: 51) == (50, .previous))
        #expect(match(queue.order[51], current: 51, sameSong: true) == (51, .same))
    }

    @Test func leftoverQueueSongIsASkipButAnotherPlaylistIsSwitchingAway() {
        #expect(match("spotify:track:leftover", current: 51) == (nil, .next))
        #expect(match("spotify:track:other", current: 51, context: "spotify:playlist:x") == (nil, .outside))
    }
}

@Suite("Spotify polling")
@MainActor
struct SpotifyPollingTests {
    @Test func everySecondWhileSkipsAreLikely() {
        #expect(SpotifyPlayer.pollInterval(isPlaying: true, progressMs: 3000, durationMs: 200_000, sinceChange: 60) == 1)
        #expect(SpotifyPlayer.pollInterval(isPlaying: true, progressMs: 90_000, durationMs: 200_000, sinceChange: 4) == 1)  // just skipped
        #expect(SpotifyPlayer.pollInterval(isPlaying: true, progressMs: 90_000, durationMs: 200_000, sinceChange: 60) == 4)
        #expect(SpotifyPlayer.pollInterval(isPlaying: true, progressMs: 198_500, durationMs: 200_000, sinceChange: 60) == 1.8)  // right at the end
        #expect(SpotifyPlayer.pollInterval(isPlaying: false, progressMs: 3000, durationMs: 200_000, sinceChange: 1) == 10)
    }
}

@Suite("Spotify API decoding")
struct SpotifyDecodingTests {
    @Test func playlistItemsUseItemOrTrackAndSkipUnplayable() throws {
        let json = """
        {"items": [
          {"item": {"type": "track", "uri": "spotify:track:1", "name": "One", "duration_ms": 1000,
                    "artists": [{"name": "X"}, {"name": "Y"}],
                    "album": {"name": "Al", "images": [{"url": "https://i/640", "width": 640}, {"url": "https://i/300", "width": 300}, {"url": "https://i/64", "width": 64}]}}},
          {"track": {"type": "track", "uri": "spotify:track:2", "name": "Two", "duration_ms": 2000, "artists": [], "album": {"name": "B"}}},
          {"track": {"type": "track", "uri": "spotify:local:x", "name": "Local", "duration_ms": 3000, "is_local": true}},
          {"track": {"type": "track", "uri": "spotify:track:3", "name": "Gone", "duration_ms": 3000, "is_playable": false}},
          {"track": {"type": "episode", "uri": "spotify:episode:9", "name": "Pod", "duration_ms": 3000}},
          {"track": null},
          null
        ], "next": null, "total": 7}
        """
        let page = try JSONDecoder().decode(Page<APIEntry>.self, from: Data(json.utf8))
        let tracks = page.items.compactMap(\.value).compactMap(\.track)
        #expect(tracks.map(\.name) == ["One", "Two"])
        #expect(tracks[0].artistLine == "X, Y")
        #expect(tracks[0].imageURL == URL(string: "https://i/300"))
        #expect(page.total == 7)
    }

    @Test func playlistCountFromEitherField() throws {
        let json = """
        [{"id": "a", "name": "Mine", "owner": {"id": "me"}, "items": {"total": 12}},
         {"id": "b", "name": "Old", "owner": {"id": "me"}, "tracks": {"total": 4}, "collaborative": true}]
        """
        let lists = try JSONDecoder().decode([APIPlaylist].self, from: Data(json.utf8)).compactMap(\.playlist)
        #expect(lists.map(\.trackCount) == [12, 4])
        #expect(lists[1].collaborative)
    }

    @Test func playbackState() throws {
        let json = """
        {"is_playing": true, "progress_ms": 4200, "shuffle_state": true, "repeat_state": "context",
         "device": {"name": "iPhone"}, "context": {"uri": "spotify:playlist:p"},
         "item": {"type": "track", "uri": "spotify:track:1", "name": "One", "duration_ms": 9000}}
        """
        let state = try JSONDecoder().decode(APIPlayback.self, from: Data(json.utf8)).playback
        #expect(state == SpotifyPlayback(isPlaying: true, progressMs: 4200, track: song("1", 9).with(name: "One", artists: [], album: ""),
                                         shuffle: true, repeatState: "context", deviceName: "iPhone", contextURI: "spotify:playlist:p"))
    }

    @Test func errorReasons() {
        let error = SpotifyAPI.error(status: 403, data: Data(#"{"error": {"status": 403, "message": "Player command failed", "reason": "PREMIUM_REQUIRED"}}"#.utf8))
        #expect(error == .http(status: 403, message: "Player command failed", reason: "PREMIUM_REQUIRED"))
        #expect(error.errorDescription == "Spotify Premium is needed to control playback.")
    }

    @Test @MainActor func deviceChoiceDefaultsToThePhone() {
        let devices = [
            SpotifyDevice(id: "tv", name: "Fire TV", type: "TV", isActive: true),
            SpotifyDevice(id: "phone", name: "Elyes iPhone", type: "Smartphone", isActive: false),
        ]
        #expect(SpotifyPlayer.pick("", from: devices)?.id == "phone")  // not the active TV
        #expect(SpotifyPlayer.pick("Fire TV", from: devices)?.id == "tv")
        #expect(SpotifyPlayer.pick("Kitchen", from: devices) == nil)
        #expect(SpotifyPlayer.pick("", from: [devices[0]]) == nil)  // phone's Spotify not running yet
    }

    @Test func pkceChallengeMatchesRFC7636() {
        #expect(SpotifyAuth.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }
}

@Suite("Spotify stats")
struct SpotifyStatsTests {
    private func record(_ id: String, _ outcome: PlayOutcome, at seconds: Int, artist: String = "X") -> PlayRecord {
        PlayRecord(uri: id, name: id, artist: artist, outcome: outcome, positionMs: seconds * 1000, durationMs: 200_000, listenedMs: seconds * 1000)
    }

    @Test func ratesBucketsAndRankings() {
        let stats = SpotifyStats([
            record("a", .skipped, at: 5), record("a", .skipped, at: 40), record("a", .completed, at: 200),
            record("b", .completed, at: 200), record("b", .completed, at: 200), record("b", .completed, at: 200),
            record("c", .skipped, at: 150, artist: "Y"),
            record("d", .back, at: 2), record("e", .stopped, at: 60), record("f", .switched, at: 30),
        ])
        #expect(stats.plays == 7)
        #expect(stats.skips == 3)
        #expect(stats.skipTiming.map(\.count) == [1, 0, 1, 0, 1])
        #expect(stats.listenedMs == (5 + 40 + 200 * 4 + 150 + 2 + 60 + 30) * 1000)

        let skipped = stats.mostSkipped(stats.songs, minPlays: 2)
        #expect(skipped.map(\.id) == ["a"])  // c has one play only
        #expect(skipped[0].typicalSkipSeconds == 40)
        #expect(stats.neverSkipped(minPlays: 3).map(\.id) == ["b"])
        #expect(stats.mostSkipped(stats.artists, minPlays: 1).map(\.id) == ["X", "Y"])  // 2 of 6 before 1 of 1
    }
}

private extension SpotifyTrack {
    func with(name: String, artists: [String], album: String) -> SpotifyTrack {
        var copy = self
        copy.name = name
        copy.artists = artists
        copy.album = album
        return copy
    }
}

@Suite("Spotify HTTP")
struct SpotifyHTTPTests {
    /// Records which token requests forced a refresh.
    final class Tokens: @unchecked Sendable {
        private let lock = NSLock()
        private var _forced: [Bool] = []
        var forced: [Bool] { lock.withLock { _forced } }
        func token(_ force: Bool) -> String { lock.withLock { _forced.append(force) }; return force ? "fresh" : "old" }
    }

    func api(_ fake: FakeHTTP, _ tokens: Tokens = Tokens()) -> SpotifyAPI {
        var api = SpotifyAPI(token: { tokens.token($0) })
        api.http = fake.client()
        return api
    }

    @Test func aRejectedTokenIsRefreshedOnce() async throws {
        let tokens = Tokens()
        let fake = FakeHTTP([.status(401), .status(204)])
        try await api(fake, tokens).pause()
        #expect(tokens.forced == [false, true])
        #expect(fake.requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer fresh")
    }

    @Test func aSecond401IsAnError() async {
        let fake = FakeHTTP([.status(401), .status(401)])
        await #expect(throws: SpotifyError.self) { try await api(fake).pause() }
        #expect(fake.requests.count == 2)
    }

    @Test func skippingIsNotRepeatedAfterAServerError() async {
        let fake = FakeHTTP([.status(502), .status(204)])
        await #expect(throws: SpotifyError.self) { try await api(fake).next() }
        #expect(fake.requests.count == 1)  // a retry could skip two songs
    }

    @Test func readsAreRetriedTwiceAtMost() async {
        let fake = FakeHTTP([.status(503), .status(503), .status(503), .status(204)])
        await #expect(throws: SpotifyError.self) { try await api(fake).playback() }
        #expect(fake.requests.count == 3)
    }

    @Test func theAppsQuotaIsNotWaitedOut() async {
        let quota = #"{"error":{"status":429,"message":"quota","reason":"QUOTA_EXCEEDED"}}"#
        let fake = FakeHTTP([.status(429, body: quota), .status(204)])
        do {
            try await api(fake).pause()
            Issue.record("expected an error")
        } catch {
            #expect(error as? SpotifyError == .http(status: 429, message: "quota", reason: "QUOTA_EXCEEDED"))
        }
        #expect(fake.requests.count == 1)
    }

    @Test func rateLimitsAreWaitedOut() async throws {
        let fake = FakeHTTP([.status(429, headers: ["Retry-After": "3"]), .status(204)])
        try await api(fake).next()
        #expect(fake.waits == [.seconds(3)])
    }
}
