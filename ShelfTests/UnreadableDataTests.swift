import Foundation
import Testing
@testable import Shelf

/// Saved data that can't be read is never overwritten: records refuse changes, files are set aside.
@Suite("Unreadable saved data is kept")
struct UnreadableDataTests {
    /// Stands for data that no longer decodes, e.g. written by a later version or damaged.
    private let garbage = Data(#"{"not":"what was expected"}"#.utf8)
    private let start = Date(timeIntervalSince1970: 1_796_810_400)

    // MARK: Records

    @Test func readablePlanSaves() throws {
        let plan = RunPlan(name: "Intervals", steps: [.run()])
        #expect(plan.isReadable)
        try plan.setSteps([.rest()])
        #expect(plan.steps.map(\.kind) == [.rest])
    }

    @Test func unreadablePlanRefusesNewSteps() {
        let plan = RunPlan(name: "Intervals", steps: [.run()])
        plan.stepsData = garbage
        #expect(!plan.isReadable)
        #expect(plan.steps.isEmpty)
        #expect(throws: StoredDataError.self) { try plan.setSteps([.run(meters: 400)]) }
        #expect(plan.stepsData == garbage)
    }

    private func run(details: Data? = nil) -> RunRecord {
        let run = RunRecord(
            date: start, endDate: start.addingTimeInterval(600), duration: 600, distance: 2000,
            avgHeartRate: nil, maxHeartRate: nil, planName: nil, targetPace: nil,
            details: RunDetails(splits: [RunSplit(seconds: 300, endedAt: start.addingTimeInterval(300))])
        )
        if let details { run.detailsData = details }
        return run
    }

    @Test func unreadableRunRefusesHeartRateAndKeepsEverything() {
        let run = run(details: garbage)
        #expect(!run.isReadable)
        let samples = [HeartRateSample(date: start.addingTimeInterval(100), bpm: 150)]
        #expect(throws: StoredDataError.self) { try run.applyHeartRate(samples) }
        #expect(run.detailsData == garbage)
        // The totals aren't half-updated either.
        #expect(run.avgHeartRate == nil && run.maxHeartRate == nil)
    }

    @Test func unreadableRunRefusesRecalculatingDistance() {
        let run = run(details: garbage)
        #expect(throws: StoredDataError.self) { try run.recalculateDistance() }
        #expect(run.detailsData == garbage)
        #expect(run.distance == 2000)
    }

    @Test func updateDetailsEditsReadableRuns() throws {
        let run = run()
        try run.updateDetails { $0.splits[0].avgHeartRate = 140 }
        #expect(run.details.splits[0].avgHeartRate == 140)
    }

    @Test func unreadableLiftWorkoutRefusesNewExercises() {
        let workout = LiftWorkout(name: "Push", exercises: ["Bench"])
        workout.exercisesData = garbage
        #expect(!workout.isReadable)
        #expect(throws: StoredDataError.self) { try workout.setExercises(["Dips"]) }
        #expect(workout.exercisesData == garbage)
    }

    @Test func unreadableLiftSessionRefusesNewSets() {
        let session = LiftSession(workoutName: "Push", exercises: [ExerciseLog(name: "Bench")])
        session.exercisesData = garbage
        #expect(!session.isReadable)
        let typed = [ExerciseLog(name: "Bench", sets: [LiftSet(weight: 60, reps: 8)])]
        #expect(throws: StoredDataError.self) { try session.setExercises(typed) }
        #expect(session.exercisesData == garbage)
    }

    // MARK: Files

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "Unreadable Data Tests \(UUID().uuidString)")  // a space, like "Application Support"
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func missingFileLoadsAsNothing() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = JSONFile<[String]>(url: folder.appending(path: "list.json"), title: "a list")
        #expect(file.load() == nil)
    }

    @Test func fileRoundTrips() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Also creates missing folders on save.
        let file = JSONFile<[String]>(url: folder.appending(path: "sub/list.json"), title: "a list")
        file.save(["a", "b"])
        #expect(file.load() == ["a", "b"])
    }

    @Test func unreadableFileIsSetAsideNotOverwritten() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "queues.json")
        try garbage.write(to: url)
        let file = JSONFile<[String: ShuffleQueue]>(url: url, title: "your place in each shuffle")

        #expect(file.load() == nil)
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).filter { $0.contains(".broken-") }
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: folder.appending(path: kept[0])) == garbage)

        // Saving now starts a new file next to the kept one.
        file.save([:])
        #expect(file.load() == [:])
        #expect(try Data(contentsOf: folder.appending(path: kept[0])) == garbage)
    }

    @Test func brokenFileName() {
        let date = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 13, minute: 45, second: 2))!
        let url = URL(filePath: "/tmp/assistant-chat.json")
        #expect(JSONFile<[String]>.brokenURL(for: url, at: date).lastPathComponent == "assistant-chat.broken-2026-12-10-134502.json")
    }
}
