import CoreLocation

/// Turns GPS readings into distance. Used live by `RunSession` and to recalculate logged runs,
/// so both always agree.
struct DistanceTracker {
    enum Verdict: String {
        /// Counted towards distance.
        case used
        /// Accepted, but the first one after a start or resume, so there's nothing to measure from yet.
        case first
        /// Position too uncertain.
        case inaccurate
        /// Barely moving: GPS wanders a few meters while you stand still, which shouldn't count.
        case still
    }

    /// Distance is measured between averages of this many recent positions. Raw positions jitter by a meter
    /// or two every second, which added ~5% to a real 4 km run; 5 points (~13 m of running) is too short to cut corners.
    static let smoothingPoints = 5

    private(set) var distance = 0.0
    private var recent: [CLLocationCoordinate2D] = []
    private var lastSmoothed: CLLocation?

    mutating func add(_ location: CLLocation) -> Verdict {
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 25 else { return .inaccurate }
        guard location.speed < 0 || location.speed >= 0.5 else { return .still }

        recent.append(location.coordinate)
        if recent.count > Self.smoothingPoints { recent.removeFirst() }
        let count = Double(recent.count)
        let smoothed = CLLocation(
            latitude: recent.map(\.latitude).reduce(0, +) / count,
            longitude: recent.map(\.longitude).reduce(0, +) / count
        )
        defer { lastSmoothed = smoothed }
        guard let lastSmoothed else { return .first }
        distance += smoothed.distance(from: lastSmoothed)
        return .used
    }

    /// Starts measuring afresh (after a pause) without losing the distance so far.
    mutating func restart() {
        recent = []
        lastSmoothed = nil
    }
}
