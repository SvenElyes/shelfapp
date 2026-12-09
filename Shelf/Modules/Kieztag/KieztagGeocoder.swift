import Foundation

/// Where a Kieztag venue is, and what the geocoder matched it as.
struct KieztagLocation: Hashable, Sendable {
    let latitude: Double
    let longitude: Double
    /// The geocoder's name for the match ("46, Mainzer Straße, …, Berlin"), to spot a wrong street.
    let label: String
}

/// Venue text → coordinates, like `bsr.py`'s `geocode`: Nominatim (structured, then free text), BVG's geocoder as a last resort,
/// and only hits inside Berlin. Nominatim allows one request per second, so every result (found or not) is cached on disk forever.
/// The cache starts from `kieztag-geocode-seed.json`, a copy of the Python project's cache, so a fresh install has nothing to look up
/// for the venues known then. Lookups that fail on the network aren't cached: they're tried again next time.
actor KieztagGeocoder {
    static let shared = KieztagGeocoder()

    /// nil value = looked up, not found.
    private var cache: [String: KieztagLocation?]
    private var lastNominatim = ContinuousClock.now - .seconds(2)

    private static let nominatim = URL(string: "https://nominatim.openstreetmap.org/search")!
    /// Nominatim's usage policy asks apps to identify themselves.
    private static let userAgent = "Shelf-Kieztag/1.0 (personal iOS app, non-commercial)"
    private static let file = URL.applicationSupportDirectory.appending(path: "kieztag-geocode.json")

    private init() {
        var cache = Self.read(Bundle.main.url(forResource: "kieztag-geocode-seed", withExtension: "json"))
        cache.merge(Self.read(Self.file)) { $1 }
        self.cache = cache
    }

    enum Lookup: Sendable {
        case found(KieztagLocation)
        case notFound
    }

    /// What's known without a request; nil if the venue hasn't been looked up yet.
    func cached(_ key: String) -> Lookup? {
        guard let entry = cache[key] else { return nil }
        return entry.map(Lookup.found) ?? .notFound
    }

    func cached(_ keys: [String]) -> [String: Lookup] {
        Dictionary(uniqueKeysWithValues: keys.compactMap { key in cached(key).map { (key, $0) } })
    }

    /// Looks the venue up and caches the answer. Throws when a request failed (offline, Nominatim busy), so it's retried later.
    func locate(_ kieztag: Kieztag) async throws -> Lookup {
        if let known = cached(kieztag.geoKey) { return known }
        let location = try await lookUp(kieztag)
        cache[kieztag.geoKey] = .some(location)
        save()
        return location.map(Lookup.found) ?? .notFound
    }

    private func lookUp(_ k: Kieztag) async throws -> KieztagLocation? {
        var attempts: [[String: String]] = []
        if !k.plz.isEmpty { attempts.append(["street": k.query, "postalcode": k.plz, "city": "Berlin"]) }
        attempts.append(["q": "\(k.query), \(k.plz) Berlin".replacingOccurrences(of: " ,", with: ",")])
        if !k.area.isEmpty { attempts.append(["q": "\(k.query), \(k.area), Berlin"]) }
        for params in attempts {
            if let hit = try await nominatim(params), Self.inBerlin(hit) { return hit }
        }
        // Last resort: BVG's geocoder (fast, but sometimes picks the wrong street).
        let places = try await BVGClient().search("\(k.query), \(k.plz) Berlin", results: 1, poi: false, stops: false)
        guard let place = places.first, place.kind == .address else { return nil }
        let hit = KieztagLocation(
            latitude: place.latitude, longitude: place.longitude,
            label: (place.detail.map { "\(place.name), \($0)" } ?? place.name) + " (BVG)"
        )
        return Self.inBerlin(hit) ? hit : nil
    }

    private func nominatim(_ params: [String: String]) async throws -> KieztagLocation? {
        // Keep to the usage policy's one request per second. Only `locate` calls this, one venue at a time.
        let wait = lastNominatim + .milliseconds(1100) - .now
        if wait > .zero { try await Task.sleep(for: wait) }
        lastNominatim = .now

        var components = URLComponents(url: Self.nominatim, resolvingAgainstBaseURL: false)!
        let query = params.merging(["format": "jsonv2", "limit": "1", "countrycodes": "de"]) { $1 }
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw URLError(.badServerResponse) }

        struct Hit: Decodable { let lat: String; let lon: String; let display_name: String }
        guard let hit = try JSONDecoder().decode([Hit].self, from: data).first,
              let lat = Double(hit.lat), let lon = Double(hit.lon)
        else { return nil }
        return KieztagLocation(latitude: lat, longitude: lon, label: hit.display_name)
    }

    private static func inBerlin(_ hit: KieztagLocation) -> Bool {
        (52.33...52.68).contains(hit.latitude) && (13.08...13.77).contains(hit.longitude)
    }

    // MARK: Disk cache, in bsr.py's format: { "query|plz": [lat, lon, label] | null }

    private static func read(_ url: URL?) -> [String: KieztagLocation?] {
        guard let url, let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        var out: [String: KieztagLocation?] = [:]
        for (key, value) in object {
            if let entry = value as? [Any], entry.count >= 2,
               let lat = (entry[0] as? NSNumber)?.doubleValue, let lon = (entry[1] as? NSNumber)?.doubleValue {
                out[key] = .some(KieztagLocation(latitude: lat, longitude: lon, label: entry.count > 2 ? entry[2] as? String ?? "" : ""))
            } else if value is NSNull {
                out[key] = .some(nil)
            }
        }
        return out
    }

    private func save() {
        var object: [String: Any] = [:]
        for (key, location) in cache {
            object[key] = location.map { [$0.latitude, $0.longitude, $0.label] as [Any] } ?? NSNull()
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.file, options: .atomic)
    }
}
