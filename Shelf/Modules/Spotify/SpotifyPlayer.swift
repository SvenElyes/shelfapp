import Foundation
import SwiftData
import UIKit

/// Runs a shuffle session: sends Shelf's order to Spotify, watches the player every few seconds (kept awake by
/// `SilentAudio`), logs every play, and keeps feeding songs.
///
/// Feeding: the session starts with up to 50 songs as one `uris` list (Spotify's own shuffle off). When the last of them
/// is playing, the next 10 are added to Spotify's queue. If Spotify's autoplay takes over anyway (e.g. skipping through
/// the last song before Shelf looked), the shuffle is put back instead of ending the session.
@MainActor @Observable
final class SpotifyPlayer {
    static let shared = SpotifyPlayer()

    private static let firstBatch = 50
    private static let refill = 10
    private static let pauseLimit: TimeInterval = 30 * 60
    static let crossfadeKey = "spotify.crossfadeSeconds"

    private(set) var playback: SpotifyPlayback?
    /// When `playback` was true, to move the progress bar between samples.
    private(set) var playbackAt = Date.now
    private(set) var source: SpotifySource?
    private(set) var queue: ShuffleQueue?
    private(set) var status: String?
    private(set) var error: String?
    private(set) var isStarting = false
    var isActive: Bool { loop != nil }

    /// Songs of the current source, for "up next".
    private(set) var tracks: [String: SpotifyTrack] = [:]
    /// Song playing now, as a virtual index into `queue`.
    private(set) var currentIndex: Int?

    private var tracker = PlayTracker()
    private var sentUpTo = 0
    private var loop: Task<Void, Never>?
    private var nextPollAt = Date.now
    private var emptySamples = 0
    private var pausedSince: Date?
    /// Right after Shelf starts playback, Spotify may still report the song from before; don't end the session over it.
    /// Until Shelf's first song shows up (or this time passes), samples are ignored.
    private var waitingForFirstSong: Date?
    /// Spotify's context (playlist/album URI, nil for Shelf's song list) once the shuffle is playing.
    private var contextAtStart: String?
    /// First index sent this session; with `sentUpTo`, the songs Shelf handed to Spotify.
    private var firstSent = 0
    private var lastLogged: (uri: String, outcome: PlayOutcome)?
    /// Spotify's own shuffle was off at the last sample, so it's playing Shelf's list in order.
    private var spotifyInOrder = false
    private var lastSeenURI: String?
    private var lastChangeAt = Date.distantPast
    /// Plays logged this session, newest last, for the now-playing card.
    private(set) var sessionPlays: [FinishedPlay] = []
    let sessionLog = SpotifySessionLog()
    private let keepAlive = SilentAudio()
    private var api: SpotifyAPI { SpotifyAuth.shared.api }

    // MARK: Session

    func start(_ source: SpotifySource) async {
        guard !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        error = nil
        if isActive { await end(reason: nil, at: .now) }
        do {
            status = "Loading \(source.name)…"
            let songs = try await api.tracks(of: source)
            guard !songs.isEmpty else { throw SpotifyError.emptySource }
            tracks = Dictionary(songs.map { ($0.uri, $0) }, uniquingKeysWith: { first, _ in first })

            var rng = SystemRandomNumberGenerator()
            var queue = QueueStore.load(source.id) ?? ShuffleQueue(sourceID: source.id, uris: songs.map(\.uri), using: &rng)
            queue.reconcile(with: songs.map(\.uri), using: &rng)
            queue.finishPassIfNeeded(using: &rng)
            queue.shuffleRest(using: &rng)

            keepAlive.start()  // before possibly opening Spotify, so Shelf isn't suspended meanwhile
            sessionLog.begin(source)
            status = "Connecting to Spotify…"
            let device = try await findDevice()
            sessionLog.event("device", devices.first { $0.id == device }.map { "\($0.name) (\($0.type))" } ?? device)
            try? await api.setShuffle(false, deviceID: device)
            try? await api.setRepeat("off", deviceID: device)
            let count = min(Self.firstBatch, queue.count)
            let uris = (0..<count).compactMap { queue.uri(at: queue.position + $0, using: &rng) }
            try await api.play(uris: uris, deviceID: device)
            // Starting playback can bring back the device's shuffle setting, so switch it off once more.
            try? await api.setShuffle(false, deviceID: device)
            sessionLog.event("play", "\(count) songs from index \(queue.position)")

            self.source = source
            self.queue = queue
            QueueStore.save(queue)
            sentUpTo = queue.position + count
            currentIndex = nil
            tracker = PlayTracker()
            tracker.completionMarginMs = completionMargin
            emptySamples = 0
            pausedSince = nil
            firstSent = queue.position
            waitingForFirstSong = .now.addingTimeInterval(20)
            spotifyInOrder = false
            sessionPlays = []
            status = nil
            startLoop()
        } catch {
            sessionLog.event("error", error.localizedDescription)
            if !isActive {
                keepAlive.stop()
                sessionLog.close()
            }
            status = nil
            self.error = error.localizedDescription
        }
    }

    /// Pauses Spotify and ends the session, logging the song playing as stopped.
    func stop() async {
        sessionLog.event("command", "stop")
        try? await api.pause()
        await end(reason: nil, at: .now)
    }

    func next() async { await command("next") { try await self.api.next() } }
    func previous() async { await command("previous") { try await self.api.previous() } }

    func togglePlay() async {
        let playing = playback?.isPlaying == true
        await command(playing ? "pause" : "resume") { playing ? try await self.api.pause() : try await self.api.resume() }
    }

    /// Draws a new order for `source` from scratch (forgets where you were).
    func reshuffle(_ source: SpotifySource) async {
        QueueStore.remove(source.id)
        if isActive && self.source == source { await start(source) }
    }

    private func command(_ name: String, _ action: @escaping () async throws -> Void) async {
        sessionLog.event("command", name)
        do {
            try await action()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        nextPollAt = .now.addingTimeInterval(0.7)
    }

    private var completionMargin: Int {
        5000 + UserDefaults.standard.integer(forKey: Self.crossfadeKey) * 1000
    }

    /// Where to play: the chosen device's name, or empty for this iPhone.
    static let deviceKey = "spotify.deviceName"
    private var chosenDevice: String { UserDefaults.standard.string(forKey: Self.deviceKey) ?? "" }

    /// Spotify Connect devices seen last time `loadDevices` ran.
    private(set) var devices: [SpotifyDevice] = []

    func loadDevices() async {
        do {
            devices = try await api.devices()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Plays on `name` (empty: this iPhone) from now on, and moves the music there if a shuffle is running.
    func choose(device name: String) async {
        UserDefaults.standard.set(name, forKey: Self.deviceKey)
        guard isActive else { return }
        do {
            let id = try await findDevice()
            sessionLog.event("transfer", name.isEmpty ? "this iPhone" : name)
            try await api.transfer(to: id)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        nextPollAt = .now.addingTimeInterval(1.5)
        await loadDevices()
    }

    /// The chosen device. This iPhone only shows up in Spotify while its app is running, so open it if needed.
    private func findDevice() async throws -> String {
        let name = chosenDevice
        if let device = try await pickDevice(name) { return device }
        guard name.isEmpty else { throw SpotifyError.deviceUnavailable(name) }
        status = "Opening Spotify on this iPhone…"
        guard await UIApplication.shared.open(URL(string: "spotify:")!) else { throw SpotifyError.noDevice }
        for _ in 0..<20 {
            try await Task.sleep(for: .seconds(1))
            if let device = try await pickDevice(name) { return device }
        }
        throw SpotifyError.noDevice
    }

    private func pickDevice(_ name: String) async throws -> String? {
        devices = try await api.devices()
        return Self.pick(name, from: devices)?.id
    }

    /// Empty name: this phone (the only "Smartphone" Spotify lists is normally the one Shelf runs on). Otherwise by name.
    static func pick(_ name: String, from devices: [SpotifyDevice]) -> SpotifyDevice? {
        if name.isEmpty {
            let phones = devices.filter { $0.type == "Smartphone" }
            return phones.first { $0.name == UIDevice.current.name } ?? phones.first
        }
        return devices.first { $0.name == name }
    }

    private func startLoop() {
        nextPollAt = .now.addingTimeInterval(1.5)
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if Date.now >= self.nextPollAt {
                    await self.poll()
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func end(reason: String?, at: Date) async {
        for play in tracker.stop(at: at) { log(play) }
        loop?.cancel()
        loop = nil
        keepAlive.stop()
        if var queue, let currentIndex {
            // Left mid-song: that song stays unplayed. Finished or skipped: it counts as played.
            // (The unplayed rest gets a new order at the next start.)
            var rng = SystemRandomNumberGenerator()
            let uri = queue.uri(at: currentIndex, using: &rng)
            let done = lastLogged.map { $0.uri == uri && ($0.outcome == .completed || $0.outcome == .skipped) } ?? false
            queue.moveTo(done ? currentIndex + 1 : currentIndex)
            self.queue = queue
            QueueStore.save(queue)
        }
        currentIndex = nil
        status = reason
        sessionLog.event("end", reason ?? "stopped")
        sessionLog.close()
    }

    // MARK: Watching

    private func poll() async {
        let asked = Date.now
        let state: SpotifyPlayback?
        do {
            state = try await api.playback()
        } catch {
            self.error = error.localizedDescription
            sessionLog.event("error", error.localizedDescription)
            nextPollAt = .now.addingTimeInterval(5)
            return
        }
        // Spotify's numbers are from somewhere during the request; the middle is the best guess.
        let at = asked.addingTimeInterval(Date.now.timeIntervalSince(asked) / 2)
        playback = state
        playbackAt = at
        error = nil
        guard isActive, var queue else { return }

        guard let state, let track = state.track else {
            sessionLog.sample(state, at: at, index: nil, relation: nil)
            emptySamples += 1
            if emptySamples >= 2 { await end(reason: "Spotify stopped playing.", at: at) }
            nextPollAt = .now.addingTimeInterval(5)
            return
        }
        emptySamples = 0

        let sameSong = track.uri == tracker.currentURI
        var (index, relation) = Self.match(
            track.uri, queue: queue, currentIndex: currentIndex, currentIsShuffle: tracker.current?.tag != nil,
            sameSong: sameSong, sent: firstSent..<max(firstSent, sentUpTo), context: state.contextURI, contextAtStart: contextAtStart
        )

        // Right after starting, Spotify may still play what it had before (e.g. when its app was just opened).
        // Wait for Shelf's first song before logging anything, for up to 20 s.
        if let deadline = waitingForFirstSong {
            if index == firstSent || at > deadline {
                waitingForFirstSong = nil
                contextAtStart = state.contextURI
                (index, relation) = Self.match(
                    track.uri, queue: queue, currentIndex: currentIndex, currentIsShuffle: tracker.current?.tag != nil,
                    sameSong: sameSong, sent: firstSent..<max(firstSent, sentUpTo), context: state.contextURI, contextAtStart: contextAtStart
                )
            } else {
                sessionLog.sample(state, at: at, index: index, relation: relation, note: "waiting for Shelf's first song")
                scheduleNext(state, askedAt: asked)
                return
            }
        }
        sessionLog.sample(state, at: at, index: index, relation: relation)

        // Autoplay after the last song Shelf sent: not your choice, so put the shuffle back.
        if index == nil, !sameSong, let currentIndex, currentIndex >= sentUpTo - 1, state.contextURI == contextAtStart {
            for play in tracker.ingest(sampleOf(state, at: at), relation: .next, tag: nil) { log(play) }
            tracker.reset()
            await resumeShuffle(after: currentIndex, queue: &queue)
            return
        }

        let lastLookAtPrevious = tracker.current?.lastAt
        var finished = tracker.ingest(sampleOf(state, at: at), relation: relation, tag: index.map(queue.tag(for:)))
        // Skipped through several songs between two looks: Spotify was playing Shelf's list in order, so the songs in
        // between were each skipped within a few seconds. Log them (marked approximate: exact points unknown).
        let inOrder = !state.shuffle && !state.smartShuffle
        if relation == .next, spotifyInOrder, inOrder, let index, let currentIndex, index > currentIndex + 1, index - currentIndex <= 20,
           let previous = finished.first {
            var rng = SystemRandomNumberGenerator()
            finished[0].approximate = true
            let window = PlayTracker.ms(previous.endedAt.timeIntervalSince(lastLookAtPrevious ?? previous.endedAt))
            let between = (currentIndex + 1)..<index
            finished += between.compactMap { i -> FinishedPlay? in
                guard let uri = queue.uri(at: i, using: &rng), let song = tracks[uri] else { return nil }
                // All of them fit between the last look at the old song and the new song's start, so each was heard for less than that.
                return FinishedPlay(track: song, tag: queue.tag(for: i), startedAt: previous.endedAt, endedAt: previous.endedAt,
                                    positionMs: 0, listenedMs: 0, outcome: .skipped, seeked: false, approximate: true,
                                    positionBoundMs: max(1000, window))
            }
            sessionLog.event("gap", "songs \(between.lowerBound)–\(between.upperBound - 1) passed between two looks; logged as skipped")
        }
        spotifyInOrder = inOrder
        for play in finished { log(play) }
        // Songs outside the order are still logged (as "Outside the shuffle"); the session keeps going.
        status = index == nil ? "Playing something outside the shuffle. Still logging." : nil

        if let index, index != currentIndex {
            let shift = queue.moveTo(index)
            currentIndex = index - shift
            sentUpTo -= shift
            firstSent = max(0, firstSent - shift)
            QueueStore.save(queue)
        }
        self.queue = queue

        // Spotify's shuffle would play the sent songs in its own order, and repeating the list would replay them.
        if state.shuffle || state.smartShuffle {
            sessionLog.event("fix", "Spotify's \(state.smartShuffle ? "Smart Shuffle" : "shuffle") was on; turning it off")
            try? await api.setShuffle(false)
        }
        if state.repeatState == "context" { try? await api.setRepeat("off") }

        if let currentIndex, currentIndex >= sentUpTo - 1 { await refill() }

        if state.isPlaying {
            pausedSince = nil
        } else {
            pausedSince = pausedSince ?? at
            if let pausedSince, at.timeIntervalSince(pausedSince) > Self.pauseLimit {
                await end(reason: "Paused for 30 minutes, so the shuffle stopped. Start the shuffle again to carry on.", at: at)
                return
            }
        }
        scheduleNext(state, askedAt: asked)
    }

    /// Where a playing song sits in the shuffle (nil: outside it), and how it relates to the song before.
    /// Only songs Shelf sent count as the shuffle; the same song elsewhere in the playlist doesn't. A song outside the order
    /// while Spotify is still on Shelf's list (same context) came from Spotify's queue, so it counts like a next song
    /// (the one before was skipped or finished). In another context (a playlist or album you started), you switched away.
    static func match(_ uri: String, queue: ShuffleQueue, currentIndex: Int?, currentIsShuffle: Bool, sameSong: Bool,
                      sent: Range<Int>, context: String?, contextAtStart: String?) -> (index: Int?, relation: TrackRelation) {
        if sameSong { return (currentIsShuffle ? currentIndex : nil, .same) }
        let expected = currentIndex.map { $0 + 1 } ?? sent.lowerBound
        guard let index = queue.index(of: uri, near: expected), sent.contains(index) else {
            return (nil, context == contextAtStart ? .next : .outside)
        }
        if let currentIndex, index == currentIndex - 1 { return (index, .previous) }
        return (index, .next)
    }

    private func sampleOf(_ state: SpotifyPlayback, at: Date) -> PlaySample {
        PlaySample(at: at, track: state.track, progressMs: state.progressMs, isPlaying: state.isPlaying)
    }

    /// When to look next. Skips mostly happen in a song's first seconds, so look every second then (and for a while after
    /// any change, while you may be skipping on), every 4 s later in the song, right at its expected end, and every 10 s
    /// while paused. That's about as many requests as a flat 3 s, spent where they matter.
    static func pollInterval(isPlaying: Bool, progressMs: Int, durationMs: Int, sinceChange: TimeInterval) -> TimeInterval {
        guard isPlaying else { return 10 }
        let remaining = Double(durationMs - progressMs) / 1000
        let fast = progressMs < 20_000 || sinceChange < 10
        return min(fast ? 1 : 4, max(0.5, remaining + 0.3))
    }

    private func scheduleNext(_ state: SpotifyPlayback, askedAt: Date) {
        if state.track?.uri != lastSeenURI {
            lastSeenURI = state.track?.uri
            lastChangeAt = .now
        }
        let interval = Self.pollInterval(isPlaying: state.isPlaying, progressMs: state.progressMs,
                                         durationMs: state.track?.durationMs ?? 0, sinceChange: Date.now.timeIntervalSince(lastChangeAt))
        // Counted from when the last request went out, so a slow answer doesn't stretch the gap.
        nextPollAt = max(askedAt.addingTimeInterval(interval), .now.addingTimeInterval(0.2))
    }

    /// Adds the next songs to Spotify's queue, one request each.
    private func refill() async {
        guard var queue else { return }
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<min(Self.refill, queue.count) {
            guard let uri = queue.uri(at: sentUpTo, using: &rng) else { break }
            do {
                try await api.addToQueue(uri)
                sessionLog.event("queue", "added index \(sentUpTo)")
                sentUpTo += 1
            } catch {
                self.error = error.localizedDescription
                break
            }
        }
        self.queue = queue
        QueueStore.save(queue)
    }

    private func resumeShuffle(after index: Int, queue: inout ShuffleQueue) async {
        var rng = SystemRandomNumberGenerator()
        let start = index + 1
        let count = min(Self.firstBatch, queue.count)
        let uris = (0..<count).compactMap { queue.uri(at: start + $0, using: &rng) }
        do {
            sessionLog.event("resume", "autoplay took over; playing \(count) songs from index \(start)")
            try await api.play(uris: uris, deviceID: nil)
            sentUpTo = start + count
            currentIndex = nil
            let shift = queue.moveTo(start)
            sentUpTo -= shift
            firstSent = start - shift
            self.queue = queue
            QueueStore.save(queue)
            waitingForFirstSong = .now.addingTimeInterval(20)
            nextPollAt = .now.addingTimeInterval(1.5)
        } catch {
            self.error = error.localizedDescription
            await end(reason: "Couldn't carry on the shuffle.", at: .now)
        }
    }

    private func log(_ play: FinishedPlay) {
        if play.tag != nil { lastLogged = (play.track.uri, play.outcome) }  // the last shuffle song's fate decides where to resume
        guard let shuffled = source else { return }
        let source = play.tag == nil ? SpotifySource.outside : shuffled
        sessionPlays.append(play)
        sessionLog.play(play)
        let context = SpotifyModule.container.mainContext
        context.insert(SpotifyPlay(play, source: source))
        try? context.save()
    }

    // MARK: Up next

    /// The next few songs in Shelf's order.
    func upNext(_ count: Int) -> [SpotifyTrack] {
        guard let queue else { return [] }
        let from = (currentIndex ?? queue.position - 1) + 1
        return (0..<count).compactMap { offset -> SpotifyTrack? in
            let index = from + offset
            let uri: String? = index < queue.count
                ? queue.order[index]
                : queue.upcoming.flatMap { index - queue.count < $0.count ? $0[index - queue.count] : nil }
            return uri.flatMap { tracks[$0] }
        }
    }
}
