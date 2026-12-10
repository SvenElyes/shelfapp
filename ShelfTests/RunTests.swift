import CoreLocation
import Foundation
import SwiftData
import Testing
@testable import Shelf

@Suite("Run formatting")
struct RunFormatTests {
    @Test(arguments: [
        (329.6, "5:30"), (59.5, "1:00"), (3599, "59:59"),
    ])
    func pace(_ seconds: Double, _ expected: String) {
        #expect(RunFormat.pace(seconds) == expected)
    }

    @Test func invalidPaceIsDashes() {
        #expect(RunFormat.pace(nil) == "--:--")
        #expect(RunFormat.pace(.infinity) == "--:--")
        #expect(RunFormat.pace(.nan) == "--:--")
        #expect(RunFormat.pace(3600) == "--:--")
    }

    @Test func duration() {
        #expect(RunFormat.duration(59.9) == "0:59")
        #expect(RunFormat.duration(1930) == "32:10")
        #expect(RunFormat.duration(3723) == "1:02:03")
    }

    @Test func distances() {
        #expect(RunFormat.distance(5234) == "5.23 km")
        #expect(RunFormat.stepDistance(800) == "800 m")
        #expect(RunFormat.stepDistance(2000) == "2 km")
        #expect(RunFormat.spokenDistance(400) == "400 meters")
        #expect(RunFormat.spokenDistance(1000) == "1 kilometer")
        #expect(RunFormat.spokenDistance(3000) == "3 kilometers")
    }

    @Test func paceVerdict() {
        // 1 km at 5:00: within 3 s is on pace.
        #expect(RunFormat.paceVerdict(seconds: 303, meters: 1000, targetPace: 300) == "on pace")
        #expect(RunFormat.paceVerdict(seconds: 308, meters: 1000, targetPace: 300) == "8 seconds slow")
        #expect(RunFormat.paceVerdict(seconds: 295.6, meters: 1000, targetPace: 300) == "4 seconds fast")
        // 400 m at 5:00 is 120 s: 1 s is still on pace, 2 s isn't.
        #expect(RunFormat.paceVerdict(seconds: 121, meters: 400, targetPace: 300) == "on pace")
        #expect(RunFormat.paceVerdict(seconds: 118, meters: 400, targetPace: 300) == "2 seconds fast")
        // Step distance overshoots the plan slightly: compared over the distance actually run.
        #expect(RunFormat.paceVerdict(seconds: 245, meters: 812, targetPace: 300) == "on pace")
    }

    @Test func spokenDuration() {
        #expect(RunFormat.spokenDuration(45) == "45 seconds")
        #expect(RunFormat.spokenDuration(60) == "1 minute")
        #expect(RunFormat.spokenDuration(90) == "1 minute 30")
        #expect(RunFormat.spokenDuration(120) == "2 minutes")
    }
}

@Suite("Run plans")
struct PlanTests {
    @Test func stepSummaries() {
        #expect(PlanStep.run(meters: 800, pace: 330).summary == "800 m @ 5:30")
        #expect(PlanStep.run(meters: 2000, pace: nil).summary == "2 km")
        #expect(PlanStep.rest(seconds: 90).summary == "Rest 1:30")
    }

    @Test func defaults() {
        let run = PlanStep.run()
        #expect(run.kind == .run && run.meters == 1000 && run.targetPace == 360)
        #expect(PlanStep.rest().restSeconds == 120)
    }

    @Test func copyHasANewIDAndTheSameContent() {
        let step = PlanStep.run(meters: 400, pace: 300)
        var copy = step.copy()
        #expect(copy.id != step.id)
        copy.id = step.id
        #expect(copy == step)
    }

    @Test func planStepsRoundTripAndSummarize() throws {
        let steps: [PlanStep] = [.run(meters: 800, pace: 330), .rest(seconds: 120), .run(meters: 800, pace: nil)]
        let plan = RunPlan(name: "Intervals", steps: steps)
        #expect(plan.steps == steps)
        #expect(plan.summary == "3 steps · 1.60 km")
        try plan.setSteps([.rest()])
        #expect(plan.summary == "1 steps · 0.00 km")
    }

    @Test func stepResultPaceNeedsTenMeters() {
        #expect(StepResult(step: .run(), seconds: 330, meters: 1000, completed: true).pace == 330)
        #expect(StepResult(step: .run(), seconds: 5, meters: 9, completed: false).pace == nil)
    }
}

@Suite("Run tool input")
@MainActor
struct RunToolInputTests {
    @Test(arguments: [("5:30", 330), ("2:00", 120), ("20:59", 1259)])
    func validPaces(_ text: String, _ seconds: Int) throws {
        #expect(try RunModule.pace(text) == seconds)
    }

    @Test func noPaceMeansNoTarget() throws {
        #expect(try RunModule.pace(nil) == nil)
        #expect(try RunModule.pace("") == nil)
    }

    @Test(arguments: ["5:60", "1:30", "21:00", "5", "abc", "5:30:00", "-5:30"])
    func invalidPacesThrow(_ text: String) {
        #expect(throws: ModuleToolError.self) { try RunModule.pace(text) }
    }

    @Test func stepsFromJSON() throws {
        let input: JSONValue = [
            ["type": "run", "meters": 800, "pace": "5:30"],
            ["type": "rest", "rest_seconds": 90],
            ["type": "run", "meters": 2000],
        ]
        let steps = try RunModule.steps(input)
        #expect(steps.map(\.kind) == [.run, .rest, .run])
        #expect(steps.map(\.summary) == ["800 m @ 5:30", "Rest 1:30", "2 km"])
    }

    @Test(arguments: [
        nil, [] as JSONValue,
        [["type": "run"]] as JSONValue,
        [["type": "run", "meters": 0]] as JSONValue,
        [["type": "rest"]] as JSONValue,
        [["type": "walk", "meters": 100]] as JSONValue,
        [["type": "run", "meters": 400, "pace": "fast"]] as JSONValue,
    ] as [JSONValue?])
    func invalidStepsThrow(_ input: JSONValue?) {
        #expect(throws: ModuleToolError.self) { try RunModule.steps(input) }
    }
}

@Suite("DistanceTracker")
struct DistanceTrackerTests {
    /// About 10 m north of Tempelhofer Feld per step.
    static func location(_ step: Int, accuracy: Double = 5, speed: Double = 3) -> CLLocation {
        CLLocation(
            coordinate: .init(latitude: 52.4730 + Double(step) * 0.00009, longitude: 13.4010), altitude: 40,
            horizontalAccuracy: accuracy, verticalAccuracy: -1, course: 0, speed: speed, timestamp: .now
        )
    }

    @Test func rejectsInaccurateAndStandingStill() {
        var tracker = DistanceTracker()
        #expect(tracker.add(Self.location(0, accuracy: 30)) == .inaccurate)
        #expect(tracker.add(Self.location(0, accuracy: -1)) == .inaccurate)
        #expect(tracker.add(Self.location(0, speed: 0.3)) == .still)
        #expect(tracker.distance == 0)
    }

    @Test func firstReadingOnlySetsTheStartAndUnknownSpeedCounts() {
        var tracker = DistanceTracker()
        #expect(tracker.add(Self.location(0)) == .first)
        #expect(tracker.add(Self.location(1, speed: -1)) == .used)
    }

    @Test func measuresBetweenSmoothedPositions() {
        var tracker = DistanceTracker()
        for step in 0...5 { _ = tracker.add(Self.location(step)) }
        // Averages move from point 0 to the mean of points 1–5 (point 3): ~30 m.
        #expect(abs(tracker.distance - 30) < 0.5)
    }

    @Test func longStraightRun() {
        var tracker = DistanceTracker()
        for step in 0..<101 { _ = tracker.add(Self.location(step)) }
        // From point 0 to the average of the last five (point 98).
        #expect(abs(tracker.distance - 980) < 5)
    }

    @Test func restartKeepsDistanceAndSkipsTheGap() {
        var tracker = DistanceTracker()
        for step in 0...5 { _ = tracker.add(Self.location(step)) }
        let before = tracker.distance
        tracker.restart()
        #expect(tracker.add(Self.location(500)) == .first)
        #expect(tracker.distance == before)
        #expect(tracker.add(Self.location(501)) == .used)
        #expect(abs(tracker.distance - before - 5) < 0.5)
    }

    @Test func jitterWhileStandingAddsLittle() {
        var tracker = DistanceTracker()
        // 60 readings flipping 2 m either side of one spot, still reported as (slowly) moving.
        for step in 0..<60 {
            _ = tracker.add(CLLocation(
                coordinate: .init(latitude: 52.4730 + (step.isMultiple(of: 2) ? 0.000018 : -0.000018), longitude: 13.4010),
                altitude: 40, horizontalAccuracy: 5, verticalAccuracy: -1, course: 0, speed: 0.6, timestamp: .now
            ))
        }
        // Raw point-to-point would be ~236 m; the 5-point average barely moves.
        #expect(tracker.distance < 50)
    }
}

@Suite("Run records", .serialized)
@MainActor
struct RunRecordTests {
    let container: ModelContainer
    let start = Date(timeIntervalSince1970: 1_796_810_400)  // 2026-12-09T10:00:00Z

    init() throws {
        container = try ModelContainer(
            for: RunPlan.self, RunRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    private func record(duration: Double = 600, distance: Double = 2000, details: RunDetails = RunDetails()) -> RunRecord {
        let run = RunRecord(
            date: start, endDate: start.addingTimeInterval(duration), duration: duration, distance: distance,
            avgHeartRate: nil, maxHeartRate: nil, planName: nil, targetPace: nil, details: details
        )
        container.mainContext.insert(run)
        return run
    }

    @Test func paceAndTimeRange() {
        let run = record(duration: 660, distance: 2000)
        #expect(run.pace == 330)
        #expect(run.timeRange == start...start.addingTimeInterval(660))
        run.endDate = nil
        run.duration = 100
        #expect(run.timeRange.upperBound == start.addingTimeInterval(100))
        run.distance = 5
        #expect(run.pace == nil)
    }

    @Test func detailsRoundTrip() {
        let details = RunDetails(
            splits: [RunSplit(seconds: 330, endedAt: start.addingTimeInterval(330))],
            steps: [StepResult(step: .run(meters: 400), seconds: 120, meters: 400, completed: true)],
            route: [RoutePoint(.init(latitude: 52.5, longitude: 13.4))]
        )
        let run = record(details: details)
        #expect(run.details.splits == details.splits)
        #expect(run.details.steps == details.steps)
        #expect(run.details.route.first?.coordinate.latitude == 52.5)
    }

    @Test func heartRateIsMatchedByWallClockTime() throws {
        let details = RunDetails(
            splits: [
                RunSplit(seconds: 300, endedAt: start.addingTimeInterval(300)),
                RunSplit(seconds: 300, endedAt: start.addingTimeInterval(600)),
                RunSplit(seconds: 0, endedAt: nil),
            ],
            steps: [
                StepResult(step: .run(), seconds: 300, meters: 1000, completed: true,
                           startedAt: start, endedAt: start.addingTimeInterval(300)),
                StepResult(step: .rest(), seconds: 0, meters: 0, completed: false),
            ]
        )
        let run = record(duration: 600, details: details)
        let samples = [
            (-10, 200.0), (100, 120.0), (200, 140.0), (400, 160.0), (700, 210.0),
        ].map { HeartRateSample(date: start.addingTimeInterval(Double($0.0)), bpm: $0.1) }

        try run.applyHeartRate(samples)

        #expect(run.avgHeartRate == 140)
        #expect(run.maxHeartRate == 160)
        #expect(run.details.splits.map(\.avgHeartRate) == [130, 160, nil])
        #expect(run.details.steps.map(\.avgHeartRate) == [130, nil])
    }

    @Test func noSamplesInTheRunLeavesNoHeartRate() throws {
        let run = record()
        try run.applyHeartRate([HeartRateSample(date: start.addingTimeInterval(-60), bpm: 100)])
        #expect(run.avgHeartRate == nil)
        #expect(run.maxHeartRate == nil)
    }

    @Test func recalculateWithoutALogFails() throws {
        let run = record()
        run.date = Date(timeIntervalSince1970: 0)
        #expect(try !run.recalculateDistance())
    }

    @Test func recalculateRemeasuresFromTheGPSLog() throws {
        let run = record(distance: 9999)
        var log = RunDebugLog()
        // A stale cached reading far away, then 151 readings 10 m apart, one per second.
        log.gps.append(.init(time: 0, date: start, lat: 48.0, lon: 11.0, accuracy: 5, speed: 3,
                             speedAccuracy: 1, course: 0, altitude: 40, verdict: "stale"))
        for step in 0...150 {
            log.gps.append(.init(
                time: Double(step), date: start.addingTimeInterval(Double(step)),
                lat: 52.4730 + Double(step) * 0.00009, lon: 13.4010, accuracy: 5, speed: 3,
                speedAccuracy: 1, course: 0, altitude: 40, verdict: "used"
            ))
        }
        let directory = RunDebugLog.directory(for: start)
        try log.write(to: directory, start: start)
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(try run.recalculateDistance())
        // From point 0 to the average of the last five (point 148): ~1481 m.
        #expect(abs(run.distance - 1481) < 10)
        #expect(run.details.splits.count == 1)
        #expect(run.details.splits[0].endedAt != nil)
    }
}

@Suite("Heart rate import")
@MainActor
struct HeartRateImportTests {
    @Test func parsesShortcutOutput() {
        let text = """
        2026-12-09T10:00:00Z;152
        2026-12-09T10:00:01.500Z;153 count/min\r
        2026-12-09T11:00:02+01:00;98,5
        garbage
        2026-12-09T10:00:03Z;
        not a date;120
        2026-12-09T10:00:04Z;bpm 140
        """
        let samples = HeartRateImport.parse(text)
        #expect(samples.map(\.bpm) == [152, 153, 98.5, 140])
        let base = Date(timeIntervalSince1970: 1_796_810_400)
        #expect(samples.map(\.date) == [base, base + 1.5, base + 2, base + 4])
    }

    @Test func emptyInputHasNoSamples() {
        #expect(HeartRateImport.parse("").isEmpty)
    }

    @Test func averageOfNothingIsNil() {
        var average = Average()
        #expect(average.value == nil)
        average.add(100)
        average.add(110)
        #expect(average.value == 105)
    }
}
