import Foundation

/// One way of nominating candidate meeting stops. Scoring is shared (real journey times, worst person first);
/// strategies only differ in which stops they put forward. Ported from the `bvg/` Python project.
protocol MeetingStrategy: Sendable {
    var name: String { get }
    var summary: String { get }
    func candidates(for starts: [Stop], radius: Int, results: Int, client: BVGClient) async throws -> [Stop]
}

/// Every strategy; a search runs all of them and compares their best stops.
enum MeetingStrategies {
    static let all: [any MeetingStrategy] = [
        CentroidStrategy(),
        MedianStrategy(),
        UnionStrategy(),
        HubWeightedStrategy(),
        SteinerStrategy(),
        GravityStrategy(),
        TwoPassStrategy(),
    ]
}

private func centroid(of starts: [Stop]) -> (lat: Double, lon: Double) {
    (starts.map(\.latitude).reduce(0, +) / Double(starts.count),
     starts.map(\.longitude).reduce(0, +) / Double(starts.count))
}

/// Drops repeated stops, keeping the first occurrence.
private func unique(_ stops: [Stop]) -> [Stop] {
    var seen: Set<String> = []
    return stops.filter { seen.insert($0.id).inserted }
}

struct CentroidStrategy: MeetingStrategy {
    let name = "Centroid"
    let summary = "Stops around the average of everyone's position. Fast baseline, ignores the transit network."

    func candidates(for starts: [Stop], radius: Int, results: Int, client: BVGClient) async throws -> [Stop] {
        let c = centroid(of: starts)
        return try await client.nearby(latitude: c.lat, longitude: c.lon, distance: radius, results: results)
    }
}

struct MedianStrategy: MeetingStrategy {
    let name = "Median"
    let summary = "Stops around the geographic median (Weiszfeld), which one far-away person can't drag off."

    func candidates(for starts: [Stop], radius: Int, results: Int, client: BVGClient) async throws -> [Stop] {
        var (lat, lon) = centroid(of: starts)
        for _ in 0..<200 {
            let weights = starts.map { 1 / max(hypot($0.latitude - lat, $0.longitude - lon), 1e-10) }
            let total = weights.reduce(0, +)
            let newLat = zip(weights, starts).map { $0 * $1.latitude }.reduce(0, +) / total
            let newLon = zip(weights, starts).map { $0 * $1.longitude }.reduce(0, +) / total
            let converged = abs(newLat - lat) < 1e-9 && abs(newLon - lon) < 1e-9
            (lat, lon) = (newLat, newLon)
            if converged { break }
        }
        return try await client.nearby(latitude: lat, longitude: lon, distance: radius, results: results)
    }
}

struct UnionStrategy: MeetingStrategy {
    let name = "Union"
    let summary = "Stops around each person, merged. Catches off-centre hubs everyone can reach."

    func candidates(for starts: [Stop], radius: Int, results: Int, client: BVGClient) async throws -> [Stop] {
        var all: [Stop] = []
        for start in starts {
            all += try await client.nearby(latitude: start.latitude, longitude: start.longitude, distance: radius, results: results)
        }
        return unique(all)
    }
}

struct HubWeightedStrategy: MeetingStrategy {
    let name = "Hub-weighted"
    let summary = "Centroid stops, keeping only the 20 that serve the most transport modes."

    func candidates(for starts: [Stop], radius: Int, results: Int, client: BVGClient) async throws -> [Stop] {
        let c = centroid(of: starts)
        let pool = try await client.nearby(latitude: c.lat, longitude: c.lon, distance: radius, results: results)
        return Array(pool.sorted { $0.hubScore > $1.hubScore }.prefix(20))
    }
}

struct SteinerStrategy: MeetingStrategy {
    let name = "Steiner"
    let summary = "Starts at the centroid and moves halfway toward the best-connected hub, three times."

    func candidates(for starts: [Stop], radius: Int, results: Int, client: BVGClient) async throws -> [Stop] {
        var (lat, lon) = centroid(of: starts)
        var all: [Stop] = []
        for _ in 0..<3 {
            let batch = try await client.nearby(latitude: lat, longitude: lon, distance: radius, results: results)
            all += batch
            guard let best = batch.max(by: { $0.hubScore < $1.hubScore }) else { break }
            (lat, lon) = ((lat + best.latitude) / 2, (lon + best.longitude) / 2)
        }
        return unique(all)
    }
}

struct GravityStrategy: MeetingStrategy {
    let name = "Gravity"
    let summary = "Leans toward people with few stops nearby, who likely have the worst connections."

    func candidates(for starts: [Stop], radius: Int, results: Int, client: BVGClient) async throws -> [Stop] {
        var weights: [Double] = []
        for start in starts {
            let density = try await client.nearby(latitude: start.latitude, longitude: start.longitude, distance: 500, results: 30).count
            weights.append(1 / Double(max(density, 1)))
        }
        let total = weights.reduce(0, +)
        let lat = zip(weights, starts).map { $0 * $1.latitude }.reduce(0, +) / total
        let lon = zip(weights, starts).map { $0 * $1.longitude }.reduce(0, +) / total
        return try await client.nearby(latitude: lat, longitude: lon, distance: radius, results: results)
    }
}

struct TwoPassStrategy: MeetingStrategy {
    let name = "Two-pass"
    let summary = "A wide sweep around the centroid plus a close one around each person, keeping the 30 best-connected stops."

    func candidates(for starts: [Stop], radius: Int, results: Int, client: BVGClient) async throws -> [Stop] {
        let c = centroid(of: starts)
        var all = try await client.nearby(latitude: c.lat, longitude: c.lon, distance: radius * 3 / 2, results: results)
        for start in starts {
            all += try await client.nearby(latitude: start.latitude, longitude: start.longitude, distance: radius / 2, results: 20)
        }
        return Array(unique(all).sorted { $0.hubScore > $1.hubScore }.prefix(30))
    }
}
