import Foundation

/// A uniformly random order of one source's songs (Fisher–Yates via `shuffled`), played through once before a new order
/// is drawn, and remembered between sessions.
///
/// Indices are "virtual": `0..<count` is this pass, `count..<2*count` the next pass, drawn only once lookahead needs it.
/// `moveTo` rolls over to the next pass when playback reaches it.
struct ShuffleQueue: Codable, Equatable, Sendable {
    var sourceID: String
    var order: [String]
    var upcoming: [String]?
    /// Index of the song playing now, or of the next one to play between sessions.
    var position: Int
    /// 1 for the first time through.
    var pass: Int

    init(sourceID: String, uris: [String], using rng: inout some RandomNumberGenerator) {
        self.sourceID = sourceID
        self.order = Self.unique(uris).shuffled(using: &rng)
        self.position = 0
        self.pass = 1
    }

    var count: Int { order.count }

    /// Song at a virtual index; draws the next pass the first time it's reached.
    mutating func uri(at index: Int, using rng: inout some RandomNumberGenerator) -> String? {
        guard index >= 0 else { return nil }
        if index < order.count { return order[index] }
        let next = upcoming ?? order.shuffled(using: &rng)
        upcoming = next
        let offset = index - order.count
        return offset < next.count ? next[offset] : nil
    }

    /// Where `uri` sits; a song is in both passes, so the occurrence closest to `expected` wins.
    func index(of uri: String, near expected: Int) -> Int? {
        var candidates: [Int] = []
        if let i = order.firstIndex(of: uri) { candidates.append(i) }
        if let upcoming, let j = upcoming.firstIndex(of: uri) { candidates.append(order.count + j) }
        return candidates.min { abs($0 - expected) < abs($1 - expected) }
    }

    /// The pass (1-based) and in-pass index of a virtual index.
    func tag(for index: Int) -> PlayTag {
        index >= order.count
            ? PlayTag(index: index - order.count, pass: pass + 1, sourceSize: order.count)
            : PlayTag(index: index, pass: pass, sourceSize: order.count)
    }

    /// Makes `index` the current song. Returns how far indices shifted (by `count` when a new pass began, else 0).
    @discardableResult
    mutating func moveTo(_ index: Int) -> Int {
        guard index >= order.count, let next = upcoming else {
            position = index
            return 0
        }
        let shift = order.count
        order = next
        upcoming = nil
        pass += 1
        position = index - shift
        return shift
    }

    /// Starts a new pass once the old one is used up (between sessions).
    mutating func finishPassIfNeeded(using rng: inout some RandomNumberGenerator) {
        guard position >= order.count, !order.isEmpty else { return }
        order = upcoming ?? order.shuffled(using: &rng)
        upcoming = nil
        pass += 1
        position = 0
    }

    /// Draws a new random order for the songs not yet played this pass (the played ones stay played).
    /// Done at every session start: if Shelf was closed while Spotify kept playing what it had been sent, Shelf never
    /// saw those songs and still counts them as unplayed, and they would otherwise come back first, in the same order.
    mutating func shuffleRest(using rng: inout some RandomNumberGenerator) {
        guard position < order.count else { return }
        order = Array(order[..<position]) + order[position...].shuffled(using: &rng)
        upcoming = nil
    }

    /// Brings the order up to date with the playlist: removed songs drop out, new songs go to random places among
    /// those not yet played this pass, so they still get exactly one turn.
    mutating func reconcile(with uris: [String], using rng: inout some RandomNumberGenerator) {
        let fresh = Self.unique(uris)
        let keep = Set(fresh)
        upcoming = nil
        position -= order.prefix(position).count { !keep.contains($0) }
        order.removeAll { !keep.contains($0) }
        let known = Set(order)
        for uri in fresh where !known.contains(uri) {
            order.insert(uri, at: Int.random(in: position...order.count, using: &rng))
        }
        position = min(max(position, 0), order.count)
    }

    /// Drops repeats (a song added to a playlist twice gets one turn), keeping the first.
    static func unique(_ uris: [String]) -> [String] {
        var seen = Set<String>()
        return uris.filter { seen.insert($0).inserted }
    }
}

/// Where a play sat in the shuffle.
struct PlayTag: Equatable, Sendable {
    var index: Int
    var pass: Int
    var sourceSize: Int
}

/// Saved orders, one per source, in `Application Support/Spotify/queues.json`.
enum QueueStore {
    /// An unreadable file is set aside on load, so saving one queue can't wipe the others.
    private static let file = JSONFile<[String: ShuffleQueue]>(
        url: URL.applicationSupportDirectory.appending(path: "Spotify/queues.json"), title: "your place in each shuffle"
    )

    static func all() -> [String: ShuffleQueue] {
        file.load() ?? [:]
    }

    static func load(_ sourceID: String) -> ShuffleQueue? { all()[sourceID] }

    static func save(_ queue: ShuffleQueue) {
        var queues = all()
        queues[queue.sourceID] = queue
        file.save(queues)
    }

    static func remove(_ sourceID: String) {
        var queues = all()
        queues[sourceID] = nil
        file.save(queues)
    }
}
