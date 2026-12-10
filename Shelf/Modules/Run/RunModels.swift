import CoreLocation
import Foundation
import SwiftData

/// One step of a workout plan: run a distance (optionally at a target pace) or rest for a while.
struct PlanStep: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case run, rest }

    var id = UUID()
    var kind: Kind
    /// Run steps only.
    var meters = 1000
    /// Seconds per km; nil means no pace target. Run steps only.
    var targetPace: Int? = 360
    /// Rest steps only.
    var restSeconds = 120

    static func run(meters: Int = 1000, pace: Int? = 360) -> PlanStep {
        PlanStep(kind: .run, meters: meters, targetPace: pace)
    }

    static func rest(seconds: Int = 120) -> PlanStep {
        PlanStep(kind: .rest, restSeconds: seconds)
    }

    /// Same step with a fresh id, for duplicating.
    func copy() -> PlanStep {
        var step = self
        step.id = UUID()
        return step
    }

    var summary: String {
        switch kind {
        case .run:
            let distance = RunFormat.stepDistance(meters)
            guard let targetPace else { return distance }
            return "\(distance) @ \(RunFormat.pace(Double(targetPace)))"
        case .rest:
            return "Rest \(RunFormat.duration(Double(restSeconds)))"
        }
    }
}

/// A reusable workout, e.g. "6 × 800 m @ 5:30 with 2 min rest".
@Model
final class RunPlan {
    var name: String
    var createdAt: Date
    // Stored as JSON so the step list round-trips exactly, enums and optionals included.
    /// Not private only so tests can store unreadable data. Change it through `setSteps`.
    var stepsData: Data

    init(name: String, steps: [PlanStep]) {
        self.name = name
        self.createdAt = .now
        self.stepsData = (try? JSONEncoder().encode(steps)) ?? Data()
    }

    /// For showing. Empty if the saved steps can't be read (`isReadable` is then false).
    var steps: [PlanStep] { (try? decodedSteps()) ?? [] }

    /// False when the saved steps can't be read. The plan can then only be deleted, never changed.
    var isReadable: Bool { (try? decodedSteps()) != nil }

    /// Replaces the steps. Refuses if the saved ones can't be read, so they're never overwritten.
    func setSteps(_ steps: [PlanStep]) throws {
        guard isReadable else { throw StoredDataError(what: "this workout's steps") }
        stepsData = try JSONEncoder().encode(steps)
    }

    private func decodedSteps() throws -> [PlanStep] {
        try JSONDecoder().decode([PlanStep].self, from: stepsData)
    }

    var summary: String {
        let steps = steps
        let meters = steps.filter { $0.kind == .run }.reduce(0) { $0 + $1.meters }
        return "\(steps.count) steps · \(RunFormat.distance(Double(meters)))"
    }
}

struct RunSplit: Codable, Hashable {
    var seconds: Double
    var avgHeartRate: Double?
    var endedAt: Date?
}

/// How a plan step actually went.
struct StepResult: Codable, Hashable {
    var step: PlanStep
    var seconds: Double
    var meters: Double
    var avgHeartRate: Double?
    /// False when the run was ended or the step skipped before it was done.
    var completed: Bool
    var startedAt: Date?
    var endedAt: Date?

    var pace: Double? { meters >= 10 ? seconds / meters * 1000 : nil }
}

struct RoutePoint: Codable, Hashable {
    var lat: Double
    var lon: Double

    init(_ coordinate: CLLocationCoordinate2D) {
        lat = coordinate.latitude
        lon = coordinate.longitude
    }

    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

struct RunDetails: Codable {
    var splits: [RunSplit] = []
    var steps: [StepResult] = []
    var route: [RoutePoint] = []
}

/// A finished run.
@Model
final class RunRecord {
    var date: Date
    var endDate: Date?
    /// Active seconds, pauses excluded.
    var duration: Double
    var distance: Double
    var avgHeartRate: Double?
    var maxHeartRate: Double?
    /// Name of the plan that was followed, if any.
    var planName: String?
    /// Target pace of a free run, if one was set.
    var targetPace: Int?
    /// Not private only so tests can store unreadable data. Change it through `updateDetails`.
    @Attribute(.externalStorage) var detailsData: Data

    init(
        date: Date, endDate: Date, duration: Double, distance: Double,
        avgHeartRate: Double?, maxHeartRate: Double?,
        planName: String?, targetPace: Int?, details: RunDetails
    ) {
        self.date = date
        self.endDate = endDate
        self.duration = duration
        self.distance = distance
        self.avgHeartRate = avgHeartRate
        self.maxHeartRate = maxHeartRate
        self.planName = planName
        self.targetPace = targetPace
        self.detailsData = (try? JSONEncoder().encode(details)) ?? Data()
    }

    /// For showing. Empty if the saved details can't be read (`isReadable` is then false).
    var details: RunDetails { (try? decodedDetails()) ?? RunDetails() }

    /// False when the saved splits, steps and route can't be read. The run can then only be deleted, never changed.
    var isReadable: Bool { (try? decodedDetails()) != nil }

    /// Reads the details, lets `change` edit them, and saves them. Throws without changing anything
    /// if the saved details can't be read, so they're never overwritten.
    func updateDetails(_ change: (inout RunDetails) -> Void) throws {
        var details = try readableDetails()
        change(&details)
        detailsData = try JSONEncoder().encode(details)
    }

    private func decodedDetails() throws -> RunDetails {
        try JSONDecoder().decode(RunDetails.self, from: detailsData)
    }

    private func readableDetails() throws -> RunDetails {
        do {
            return try decodedDetails()
        } catch {
            throw StoredDataError(what: "this run's splits and route")
        }
    }

    var pace: Double? { distance >= 10 ? duration / distance * 1000 : nil }

    /// Wall-clock span of the run, pauses included.
    var timeRange: ClosedRange<Date> { date...(endDate ?? date.addingTimeInterval(duration)) }

    /// Re-measures distance and km splits from the run's logged GPS readings with the current `DistanceTracker`,
    /// so runs recorded before a distance fix can be corrected. Workout steps are left as they were.
    /// Returns false when the run has no GPS log. Throws, changing nothing, when the saved details can't be read.
    @discardableResult
    func recalculateDistance() throws -> Bool {
        _ = try readableDetails()
        guard let readings = RunDebugLog.gpsReadings(for: date), !readings.isEmpty else { return false }
        var tracker = DistanceTracker()
        var splits: [RunSplit] = []
        var lastSplitTime = 0.0
        var previous: RunDebugLog.GPS?
        for reading in readings where reading.verdict != "stale" {
            // A pause shows up as clock time passing without active time passing; measure afresh after it, like the live run did.
            if let previous, reading.date.timeIntervalSince(previous.date) - (reading.time - previous.time) > 5 {
                tracker.restart()
            }
            previous = reading
            _ = tracker.add(reading.location)
            if tracker.distance >= Double(splits.count + 1) * 1000 {
                splits.append(RunSplit(seconds: reading.time - lastSplitTime, endedAt: reading.date))
                lastSplitTime = reading.time
            }
        }
        try updateDetails { $0.splits = splits }
        distance = tracker.distance
        return true
    }

    /// Fills in heart rate from readings recorded elsewhere (see `HeartRateImport`).
    /// Throws, changing nothing, when the saved details can't be read.
    func applyHeartRate(_ samples: [HeartRateSample]) throws {
        func average(_ range: ClosedRange<Date>) -> Double? {
            var average = Average()
            for sample in samples where range.contains(sample.date) { average.add(sample.bpm) }
            return average.value
        }

        let runStart = date
        try updateDetails { details in
            var splitStart = runStart
            for index in details.splits.indices {
                guard let end = details.splits[index].endedAt, end >= splitStart else { continue }
                details.splits[index].avgHeartRate = average(splitStart...end)
                splitStart = end
            }
            for index in details.steps.indices {
                guard let start = details.steps[index].startedAt, let end = details.steps[index].endedAt, end >= start else { continue }
                details.steps[index].avgHeartRate = average(start...end)
            }
        }
        let inRun = samples.filter { timeRange.contains($0.date) }
        avgHeartRate = average(timeRange)
        maxHeartRate = inRun.map(\.bpm).max()
    }
}

struct HeartRateSample {
    var date: Date
    var bpm: Double
}

/// Running mean, for heart rate.
struct Average {
    private var sum = 0.0
    private var count = 0

    mutating func add(_ value: Double) {
        sum += value
        count += 1
    }

    var value: Double? { count > 0 ? sum / Double(count) : nil }
}

enum RunFormat {
    /// Seconds per km as "5:30".
    static func pace(_ secondsPerKm: Double?) -> String {
        guard let secondsPerKm, secondsPerKm.isFinite, secondsPerKm < 3600 else { return "--:--" }
        let total = Int(secondsPerKm.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// "32:10" or "1:02:03".
    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let (h, m, s) = (total / 3600, total % 3600 / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "5.23 km".
    static func distance(_ meters: Double) -> String {
        String(format: "%.2f km", meters / 1000)
    }

    /// "800 m" or "1.5 km".
    static func stepDistance(_ meters: Int) -> String {
        meters < 1000 ? "\(meters) m" : "\((Double(meters) / 1000).formatted()) km"
    }

    static func spokenDistance(_ meters: Int) -> String {
        if meters < 1000 { return "\(meters) meters" }
        return meters == 1000 ? "1 kilometer" : "\((Double(meters) / 1000).formatted()) kilometers"
    }

    /// How a finished stretch compares to its target: "8 seconds slow", "1 second fast" or "on pace".
    /// Within 1% of the target time (at least 1 s) counts as on pace: 3 s over a km at 5:00, 1 s over 400 m.
    static func paceVerdict(seconds: Double, meters: Double, targetPace: Int) -> String {
        let targetSeconds = Double(targetPace) * meters / 1000
        let diff = Int((seconds - targetSeconds).rounded())
        guard abs(diff) > max(1, Int((targetSeconds * 0.01).rounded())) else { return "on pace" }
        return "\(abs(diff)) \(abs(diff) == 1 ? "second" : "seconds") \(diff > 0 ? "slow" : "fast")"
    }

    static func spokenDuration(_ seconds: Int) -> String {
        let (m, s) = (seconds / 60, seconds % 60)
        let minutes = m == 1 ? "1 minute" : "\(m) minutes"
        if m == 0 { return "\(s) seconds" }
        return s == 0 ? minutes : "\(minutes) \(s)"
    }
}
