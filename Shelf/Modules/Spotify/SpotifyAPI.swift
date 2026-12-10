import Foundation

/// A song as Shelf needs it. Built from Spotify's track object, which is decoded leniently (see `APITrack`).
struct SpotifyTrack: Codable, Hashable, Sendable {
    var uri: String
    var name: String
    var durationMs: Int
    var artists: [String]
    var album: String
    var imageURL: URL?

    var artistLine: String { artists.joined(separator: ", ") }
}

struct SpotifyPlaylist: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var ownerID: String
    var collaborative: Bool
    var trackCount: Int?
    var imageURL: URL?
}

/// What gets shuffled: Liked Songs or one playlist.
struct SpotifySource: Codable, Hashable, Sendable, Identifiable {
    static let likedID = "liked"
    var id: String
    var name: String

    static let liked = SpotifySource(id: likedID, name: "Liked Songs")
    /// Songs heard during a session that weren't in Shelf's order (Spotify's queue, another playlist). Logged, but kept out of the stats.
    static let outside = SpotifySource(id: "outside", name: "Outside the shuffle")
}

struct SpotifyPlayback: Sendable, Equatable {
    var isPlaying: Bool
    var progressMs: Int
    var track: SpotifyTrack?
    var shuffle: Bool
    /// Spotify's Smart Shuffle, which mixes recommended songs into what's playing.
    var smartShuffle: Bool = false
    var repeatState: String
    var deviceName: String?
    /// The playlist/album being played; nil when playing a plain list of songs, as Shelf does.
    var contextURI: String? = nil
}

struct SpotifyDevice: Sendable, Equatable {
    var id: String
    var name: String
    var type: String
    var isActive: Bool
}

enum SpotifyError: LocalizedError, Equatable {
    case notSignedIn
    case noDevice
    case deviceUnavailable(String)
    case emptySource
    case signInFailed(String)
    case http(status: Int, message: String, reason: String?)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "Not signed in to Spotify."
        case .noDevice: "Spotify isn't reachable. Open the Spotify app once, then try again."
        case .deviceUnavailable(let name): "\(name) isn't available in Spotify right now. Turn it on, or pick another device under Play on."
        case .emptySource: "No playable songs in there. (Spotify only lets apps read playlists you made yourself.)"
        case .signInFailed(let message): "Sign-in failed: \(message)"
        case .http(let status, let message, let reason):
            switch (status, reason) {
            case (403, "PREMIUM_REQUIRED"): "Spotify Premium is needed to control playback."
            case (404, "NO_ACTIVE_DEVICE"): "No active Spotify device. Open Spotify on your phone and try again."
            case (429, "QUOTA_EXCEEDED"): "Spotify's request quota for this app is used up. Try again later."
            case (403, _) where message.localizedCaseInsensitiveContains("user may not be registered"):
                "This Spotify account isn't allowed in your app. Add it under User Management in the Spotify dashboard."
            default: "Spotify error \(status): \(message)"
            }
        }
    }
}

// MARK: - Client

/// The Spotify Web API. Retries once with a fresh token on 401; `HTTPClient` waits out 429s and outages.
struct SpotifyAPI: Sendable {
    /// Returns a valid access token; `true` forces a refresh (after a 401).
    let token: @Sendable (_ forceRefresh: Bool) async throws -> String
    var http = HTTPClient()

    static let base = "https://api.spotify.com/v1"

    /// The response body, or nil for an empty one (204 and most player commands).
    func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data? {
        var forced = false
        while true {
            guard var components = URLComponents(string: path.hasPrefix("https://") ? path : Self.base + path) else {
                throw SpotifyError.http(status: 0, message: "Bad URL \(path)", reason: nil)
            }
            if !query.isEmpty { components.queryItems = (components.queryItems ?? []) + query }
            var request = URLRequest(url: components.url!)
            request.httpMethod = method
            request.timeoutInterval = 15
            request.setValue("Bearer \(try await token(forced))", forHTTPHeaderField: "Authorization")
            if let body {
                request.httpBody = body
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            } else if method != "GET" {
                request.setValue("0", forHTTPHeaderField: "Content-Length")
            }

            let response = try await http.send(request, retry: Self.retryPolicy(for: method))
            if response.isOK { return response.status == 204 || response.data.isEmpty ? nil : response.data }
            if response.status == 401, !forced {
                forced = true
                continue
            }
            throw Self.error(status: response.status, data: response.data)
        }
    }

    /// Reads and settings (GET, PUT: play this list, shuffle off) can be repeated. POSTs can't: a lost answer to
    /// "next" or "add to queue" would skip or queue twice, so those only retry a 429. Two retries at most,
    /// because the player polls every second or so. A 429 for the app's quota isn't waited out.
    static func retryPolicy(for method: String) -> RetryPolicy {
        var policy: RetryPolicy = method == "POST" ? .postSafe : .standard
        policy.maxRetries = 2
        policy.shouldRetry = { response in
            if case .http(_, _, "QUOTA_EXCEEDED") = SpotifyAPI.error(status: response.status, data: response.data) { return false }
            return true
        }
        return policy
    }

    func get<T: Decodable>(_ type: T.Type, _ path: String, query: [URLQueryItem] = []) async throws -> T? {
        guard let data = try await request("GET", path, query: query) else { return nil }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func error(status: Int, data: Data) -> SpotifyError {
        struct Body: Decodable {
            struct Inner: Decodable { let message: String?; let reason: String? }
            let error: Inner?
        }
        let inner = (try? JSONDecoder().decode(Body.self, from: data))?.error
        let message = inner?.message ?? String(decoding: data.prefix(200), as: UTF8.self)
        return .http(status: status, message: message, reason: inner?.reason)
    }

    /// Follows `next` links until the last page.
    private func all<T: Decodable>(_ type: T.Type, _ path: String, query: [URLQueryItem]) async throws -> [T] {
        var results: [T] = []
        var next: String? = path
        var firstQuery = query
        while let url = next {
            guard let page = try await get(Page<T>.self, url, query: firstQuery) else { break }
            results += page.items.compactMap(\.value)
            next = page.next
            firstQuery = []  // the next link already carries them
        }
        return results
    }
}

// MARK: - Endpoints

extension SpotifyAPI {
    func currentUserID() async throws -> String {
        struct Me: Decodable { let id: String }
        guard let me = try await get(Me.self, "/me") else { throw SpotifyError.notSignedIn }
        return me.id
    }

    func playlists() async throws -> [SpotifyPlaylist] {
        try await all(APIPlaylist.self, "/me/playlists", query: [URLQueryItem(name: "limit", value: "50")])
            .compactMap(\.playlist)
    }

    func likedCount() async throws -> Int? {
        try await get(Page<APIEntry>.self, "/me/tracks", query: [URLQueryItem(name: "limit", value: "1")])?.total
    }

    /// Every playable song in the source, in Spotify's order.
    func tracks(of source: SpotifySource) async throws -> [SpotifyTrack] {
        let market = URLQueryItem(name: "market", value: "from_token")  // fills in is_playable
        let entries: [APIEntry]
        if source.id == SpotifySource.likedID {
            entries = try await all(APIEntry.self, "/me/tracks", query: [URLQueryItem(name: "limit", value: "50"), market])
        } else {
            entries = try await all(APIEntry.self, "/playlists/\(source.id)/items", query: [
                URLQueryItem(name: "limit", value: "50"), market, URLQueryItem(name: "additional_types", value: "track"),
            ])
        }
        return entries.compactMap(\.track)
    }

    func playback() async throws -> SpotifyPlayback? {
        try await get(APIPlayback.self, "/me/player", query: [URLQueryItem(name: "additional_types", value: "track")])?.playback
    }

    func devices() async throws -> [SpotifyDevice] {
        struct Devices: Decodable { let devices: [Lossy<APIDevice>] }
        return try await get(Devices.self, "/me/player/devices")?.devices.compactMap { $0.value?.device } ?? []
    }

    func play(uris: [String], deviceID: String?) async throws {
        let body = try JSONEncoder().encode(["uris": uris])
        _ = try await request("PUT", "/me/player/play", query: Self.device(deviceID), body: body)
    }

    /// Moves playback (song, position and queue) to another device and keeps it playing.
    func transfer(to deviceID: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["device_ids": [deviceID], "play": true])
        _ = try await request("PUT", "/me/player", body: body)
    }

    func resume() async throws { _ = try await request("PUT", "/me/player/play") }
    func pause() async throws { _ = try await request("PUT", "/me/player/pause") }
    func next() async throws { _ = try await request("POST", "/me/player/next") }
    func previous() async throws { _ = try await request("POST", "/me/player/previous") }

    func setShuffle(_ on: Bool, deviceID: String? = nil) async throws {
        _ = try await request("PUT", "/me/player/shuffle", query: [URLQueryItem(name: "state", value: on ? "true" : "false")] + Self.device(deviceID))
    }

    /// "off", "track" or "context".
    func setRepeat(_ state: String, deviceID: String? = nil) async throws {
        _ = try await request("PUT", "/me/player/repeat", query: [URLQueryItem(name: "state", value: state)] + Self.device(deviceID))
    }

    func addToQueue(_ uri: String, deviceID: String? = nil) async throws {
        _ = try await request("POST", "/me/player/queue", query: [URLQueryItem(name: "uri", value: uri)] + Self.device(deviceID))
    }

    private static func device(_ id: String?) -> [URLQueryItem] {
        id.map { [URLQueryItem(name: "device_id", value: $0)] } ?? []
    }
}

// MARK: - Response shapes
// Decoded leniently: Spotify renamed playlist fields in February 2026 (tracks → items, track → item), and lists may hold nulls.

struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(T.self)
    }
}

struct Page<T: Decodable>: Decodable {
    let items: [Lossy<T>]
    let next: String?
    let total: Int?
}

struct APITrack: Decodable {
    struct Named: Decodable { let name: String? }
    struct Image: Decodable { let url: URL?; let width: Int? }
    struct Album: Decodable { let name: String?; let images: [Image]? }

    let uri: String?
    let name: String?
    let duration_ms: Int?
    let type: String?
    let is_local: Bool?
    let is_playable: Bool?
    let artists: [Named]?
    let album: Album?

    var track: SpotifyTrack? {
        guard (type ?? "track") == "track", is_local != true, is_playable != false,
              let uri, uri.hasPrefix("spotify:track:"), let name, let duration_ms, duration_ms > 0 else { return nil }
        // The smallest image that is still sharp in the now-playing card (images come largest first).
        let images = album?.images ?? []
        let image = images.filter { ($0.width ?? 0) >= 250 }.last ?? images.first
        return SpotifyTrack(
            uri: uri, name: name, durationMs: duration_ms,
            artists: (artists ?? []).compactMap(\.name), album: album?.name ?? "", imageURL: image?.url
        )
    }
}

/// One row of a playlist (`item`, formerly `track`) or of Liked Songs (`track`).
struct APIEntry: Decodable {
    let track: SpotifyTrack?

    private enum Keys: String, CodingKey { case item, track }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        let item = (try? container.decodeIfPresent(APITrack.self, forKey: .item)) ?? nil
        let legacy = (try? container.decodeIfPresent(APITrack.self, forKey: .track)) ?? nil
        track = item?.track ?? legacy?.track
    }
}

struct APIPlaylist: Decodable {
    struct Owner: Decodable { let id: String? }
    struct Count: Decodable { let total: Int? }

    let id: String?
    let name: String?
    let owner: Owner?
    let collaborative: Bool?
    let items: Count?
    let tracks: Count?
    let images: [APITrack.Image]?

    var playlist: SpotifyPlaylist? {
        guard let id, let name else { return nil }
        return SpotifyPlaylist(
            id: id, name: name, ownerID: owner?.id ?? "", collaborative: collaborative ?? false,
            trackCount: items?.total ?? tracks?.total, imageURL: images?.last?.url ?? images?.first?.url
        )
    }
}

struct APIPlayback: Decodable {
    struct Device: Decodable { let name: String? }

    let is_playing: Bool?
    let progress_ms: Int?
    let item: APITrack?
    let shuffle_state: Bool?
    let smart_shuffle: Bool?
    let repeat_state: String?
    let device: Device?
    let context: Context?
    struct Context: Decodable { let uri: String? }

    var playback: SpotifyPlayback {
        SpotifyPlayback(
            isPlaying: is_playing ?? false, progressMs: progress_ms ?? 0, track: item?.track,
            shuffle: shuffle_state ?? false, smartShuffle: smart_shuffle ?? false, repeatState: repeat_state ?? "off", deviceName: device?.name,
            contextURI: context?.uri
        )
    }
}

struct APIDevice: Decodable {
    let id: String?
    let name: String?
    let type: String?
    let is_active: Bool?
    let is_restricted: Bool?

    var device: SpotifyDevice? {
        guard let id, is_restricted != true else { return nil }
        return SpotifyDevice(id: id, name: name ?? "", type: type ?? "", isActive: is_active ?? false)
    }
}
