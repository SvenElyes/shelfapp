import Foundation

/// A BVG stop, as returned by v6.bvg.transport.rest.
struct Stop: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let latitude: Double
    let longitude: Double
    /// Transport mode (subway, tram, bus, …) → served at this stop.
    var products: [String: Bool] = [:]

    /// Number of transport modes served; a rough proxy for how well connected a stop is.
    var hubScore: Int { products.values.filter(\.self).count }
}

/// Something the user can pick as a start: a stop, an address, or a place like a park or a bar.
struct TransitPlace: Hashable, Codable, Sendable {
    enum Kind: String, Codable, Sendable { case stop, address, poi }

    let kind: Kind
    /// Only for stops.
    let stopID: String?
    let name: String
    /// Lines served at a stop ("U · Bus"), or the district of an address.
    let detail: String?
    let latitude: Double
    let longitude: Double

    /// `/journeys` parameters for this place as the `prefix` ("from" or "to") end.
    func journeyParameters(_ prefix: String) -> [String: String] {
        if let stopID { return [prefix: stopID] }
        return [
            "\(prefix).address": detail.map { "\(name), \($0)" } ?? name,
            "\(prefix).latitude": "\(latitude)",
            "\(prefix).longitude": "\(longitude)",
        ]
    }
}

/// A journey's planned door-to-door time and the lines it rides, in order (walks aren't listed).
struct TransitJourney: Hashable, Sendable {
    let minutes: Double
    let lines: [String]
}

enum BVGError: LocalizedError {
    case notFound(String)
    /// The router answered but found no journey (HAFAS errors not caused by the server).
    case noRoute
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .notFound(let query): "Nothing found for “\(query)”."
        case .noRoute: "No connection found."
        case .http(let status): "BVG server error (\(status))."
        }
    }
}

/// Plain HTTP client for the public BVG REST API. No key needed; it's rate-limited, so 429s and outages are retried.
struct BVGClient: Sendable {
    private static let base = URL(string: "https://v6.bvg.transport.rest")!

    /// 429s and outages are retried; a "no route" answer is a result, not an outage, so it never is.
    var http = HTTPClient(retry: {
        var policy = RetryPolicy.standard
        policy.shouldRetry = { !BVGClient.isNoRoute($0.data) }
        return policy
    }())

    /// Stops, addresses and places matching partly typed text, best match first.
    /// `poi`/`stops` false leave places or stops out (e.g. addresses only, for geocoding).
    func search(_ text: String, results: Int = 6, poi: Bool = true, stops: Bool = true) async throws -> [TransitPlace] {
        let places: [Place] = try await get("/locations", [
            "query": text, "results": "\(results)", "poi": "\(poi)", "stops": "\(stops)", "addresses": "true", "linesOfStops": "false",
        ])
        return places.compactMap(\.transitPlace)
    }

    /// Free text → the stop of the best match (for text the user didn't pick a suggestion for).
    func resolve(_ query: String) async throws -> Stop {
        guard let place = try await search(query, results: 1).first else { throw BVGError.notFound(query) }
        return try await stop(for: place)
    }

    /// The stop itself, or the stop nearest to an address or place.
    func stop(for place: TransitPlace) async throws -> Stop {
        if let id = place.stopID {
            return Stop(id: id, name: place.name, latitude: place.latitude, longitude: place.longitude)
        }
        guard let stop = try await nearby(latitude: place.latitude, longitude: place.longitude, results: 1).first
        else { throw BVGError.notFound(place.name) }
        return stop
    }

    func nearby(latitude: Double, longitude: Double, distance: Int = 2000, results: Int = 30) async throws -> [Stop] {
        let places: [Place] = try await get("/locations/nearby", [
            "latitude": "\(latitude)", "longitude": "\(longitude)",
            "distance": "\(distance)", "results": "\(results)",
        ])
        return places.compactMap(\.stop)
    }

    /// Minutes of the first journey leaving at `departure`, or nil if there's no connection.
    /// Throws when the request itself failed, so callers can tell "unreachable" from "unknown".
    func journeyMinutes(from: String, to: String, departure: Date) async throws -> Double? {
        let response: JourneysResponse
        do {
            response = try await get("/journeys", [
                "from": from, "to": to, "results": "1", "stopovers": "false",
                "departure": departure.ISO8601Format(),
            ])
        } catch BVGError.noRoute {
            return nil
        }
        return response.minutes
    }

    /// The first journey from one place to another leaving at `departure`, door to door: stops are routed by id,
    /// addresses and places by their coordinates. Nil if there's no connection; throws when the request itself failed.
    func journey(from origin: TransitPlace, to destination: TransitPlace, departure: Date) async throws -> TransitJourney? {
        var query = ["results": "1", "stopovers": "false", "departure": departure.ISO8601Format()]
        query.merge(origin.journeyParameters("from")) { $1 }
        query.merge(destination.journeyParameters("to")) { $1 }
        do {
            let response: JourneysResponse = try await get("/journeys", query)
            guard let minutes = response.minutes else { return nil }
            return TransitJourney(minutes: minutes, lines: response.lineNames)
        } catch BVGError.noRoute {
            return nil
        }
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
        var components = URLComponents(url: Self.base.appending(path: path), resolvingAgainstBaseURL: false)!
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        let response = try await http.send(URLRequest(url: components.url!))
        if response.isOK { return try response.decode(T.self) }
        if Self.isNoRoute(response.data) { throw BVGError.noRoute }
        throw BVGError.http(response.status)
    }

    /// HAFAS "no route"/bad-input errors come back as 4xx/5xx with `isHafasError: true, isCausedByServer: false`.
    static func isNoRoute(_ data: Data) -> Bool {
        guard let error = try? JSONDecoder().decode(APIError.self, from: data) else { return false }
        return error.isHafasError == true && error.isCausedByServer == false
    }
}

/// A `/locations` result: a stop (coordinates nested in `location`), or an address or POI (coordinates at the top level).
struct Place: Decodable {
    struct Location: Decodable {
        let latitude: Double?
        let longitude: Double?
    }

    let type: String
    let id: String?
    /// Stops and POIs ("Tempelhofer Feld, 12099 Berlin-Tempelhof").
    let name: String?
    /// Addresses ("Eresburgstraße 5, Berlin-Tempelhof").
    let address: String?
    let poi: Bool?
    let latitude: Double?
    let longitude: Double?
    let location: Location?
    let products: [String: Bool]?

    private static let modes = [
        ("subway", "U"), ("suburban", "S"), ("tram", "Tram"), ("bus", "Bus"),
        ("ferry", "Ferry"), ("regional", "Regional"), ("express", "Express"),
    ]

    var transitPlace: TransitPlace? {
        if let stop {
            let modes = Self.modes.filter { stop.products[$0.0] == true }.map(\.1)
            return TransitPlace(
                kind: .stop, stopID: stop.id, name: stop.name,
                detail: modes.isEmpty ? nil : modes.joined(separator: " · "),
                latitude: stop.latitude, longitude: stop.longitude
            )
        }
        guard let label = name ?? address, let latitude, let longitude else { return nil }
        // "Street 5, District": the part after the first comma becomes the detail line.
        let comma = label.firstRange(of: ", ")
        return TransitPlace(
            kind: poi == true ? .poi : .address, stopID: nil,
            name: comma.map { String(label[..<$0.lowerBound]) } ?? label,
            detail: comma.map { String(label[$0.upperBound...]) },
            latitude: latitude, longitude: longitude
        )
    }

    var stop: Stop? {
        guard type == "stop", let id, let name, let lat = location?.latitude, let lon = location?.longitude else { return nil }
        return Stop(
            id: id,
            // "U Mehringdamm [Pos 7 Endstelle]" is a platform of U Mehringdamm; keep just the station name.
            name: name.replacingOccurrences(of: " (Berlin)", with: "")
                .replacing(/\s\[.*\]$/, with: ""),
            latitude: lat, longitude: lon,
            products: products ?? [:]
        )
    }
}

struct JourneysResponse: Decodable {
    struct Journey: Decodable { let legs: [Leg] }
    struct Leg: Decodable {
        struct Line: Decodable { let name: String? }
        let line: Line?
        let departure: String?
        let plannedDeparture: String?
        let arrival: String?
        let plannedArrival: String?
    }

    let journeys: [Journey]?

    /// Planned door-to-door minutes of the first journey (first leg's departure to last leg's arrival), or nil without one.
    var minutes: Double? {
        guard let legs = journeys?.first?.legs,
              let dep = legs.first?.plannedDeparture ?? legs.first?.departure,
              let arr = legs.last?.plannedArrival ?? legs.last?.arrival,
              let depDate = try? Date(dep, strategy: .iso8601),
              let arrDate = try? Date(arr, strategy: .iso8601)
        else { return nil }
        return arrDate.timeIntervalSince(depDate) / 60
    }

    /// Line names of the first journey ("U8", "M10"), walking legs left out.
    var lineNames: [String] {
        journeys?.first?.legs.compactMap { $0.line?.name } ?? []
    }
}

private struct APIError: Decodable {
    let isHafasError: Bool?
    let isCausedByServer: Bool?
}
