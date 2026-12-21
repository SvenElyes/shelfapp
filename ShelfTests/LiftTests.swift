import Foundation
import Testing
@testable import Shelf

@Suite("Lift")
struct LiftTests {
    private func session(_ name: String, daysAgo: Double, _ exercises: [ExerciseLog]) -> LiftSession {
        let session = LiftSession(workoutName: name, exercises: exercises)
        session.date = Date(timeIntervalSince1970: 1_796_810_400 - daysAgo * 86400)
        return session
    }

    @Test func setCountAndVolume() {
        let lift = session("Push", daysAgo: 0, [
            ExerciseLog(name: "Bench", sets: [LiftSet(weight: 60, reps: 8), LiftSet(weight: 62.5, reps: 6)]),
            ExerciseLog(name: "Dips", sets: [LiftSet(weight: 0, reps: 12)]),
            ExerciseLog(name: "Skipped"),
        ])
        #expect(lift.setCount == 3)
        #expect(lift.volume == 60 * 8 + 62.5 * 6)  // bodyweight adds nothing
    }

    @Test func exercisesRoundTripInOrder() throws {
        let workout = LiftWorkout(name: "Pull", exercises: ["Rows", "Pull-ups", "Curls"])
        #expect(workout.exercises == ["Rows", "Pull-ups", "Curls"])
        try workout.setExercises(workout.exercises + ["Face pulls"])
        #expect(workout.exercises.last == "Face pulls")
    }

    @Test func lastSetsComeFromTheNewestSessionWithThatExercise() {
        let history = [
            session("Push", daysAgo: 7, [ExerciseLog(name: "Bench", sets: [LiftSet(weight: 55, reps: 8)])]),
            session("Push", daysAgo: 1, [ExerciseLog(name: "bench", sets: [])]),  // empty: skipped
            session("Push", daysAgo: 3, [ExerciseLog(name: "BENCH", sets: [LiftSet(weight: 60, reps: 8)])]),
            session("Legs", daysAgo: 0, [ExerciseLog(name: "Squat", sets: [LiftSet(weight: 80, reps: 5)])]),
        ]
        #expect(LiftSession.lastSets(for: "Bench", in: history) == [LiftSet(weight: 60, reps: 8)])
        #expect(LiftSession.lastSets(for: "squat", in: history) == [LiftSet(weight: 80, reps: 5)])
        #expect(LiftSession.lastSets(for: "Deadlift", in: history).isEmpty)
        #expect(LiftSession.lastSets(for: "Bench", in: []).isEmpty)
    }

    @Test func numberAcceptsCommaOrPoint() {
        #expect(LiftFormat.number("42,5") == 42.5)
        #expect(LiftFormat.number(" 42.5 ") == 42.5)
        #expect(LiftFormat.number("40") == 40)
        #expect(LiftFormat.number("") == nil)
        #expect(LiftFormat.number("abc") == nil)
    }

    @Test func setText() {
        #expect(LiftFormat.set(LiftSet(weight: 40, reps: 8)) == "40 kg × 8")
        #expect(LiftFormat.set(LiftSet(weight: 0, reps: 12)) == "12 reps")
    }

    @Test func weightDropsTrailingZerosAndRoundsToTwoDecimals() {
        #expect(LiftFormat.weight(40) == 40.0.formatted(.number.precision(.fractionLength(0))))
        #expect(LiftFormat.weight(42.5) == 42.5.formatted(.number.precision(.fractionLength(1))))
        #expect(LiftFormat.weight(1.256) == 1.26.formatted(.number.precision(.fractionLength(2))))
    }

    @Test func volumeIsRoundedKilograms() {
        #expect(LiftFormat.volume(12345.6) == "\(12346.formatted()) kg")
    }

    // MARK: Exercises: same name = same exercise

    private func workout(_ name: String, _ exercises: [String], made: Double) -> LiftWorkout {
        let workout = LiftWorkout(name: name, exercises: exercises)
        workout.createdAt = Date(timeIntervalSince1970: made)
        return workout
    }

    @Test func nameKeyIgnoresCaseAndSpacing() {
        #expect(LiftExerciseName.key("  Bench   Press ") == "bench press")
        #expect(LiftExerciseName.key("bench press") == LiftExerciseName.key("BENCH PRESS"))
        #expect(LiftExerciseName.key("Bench") != LiftExerciseName.key("Bench press"))
        #expect(LiftExerciseName.cleaned("  Bench   Press ") == "Bench Press")
    }

    @Test func lastSetsMatchNamesWithExtraSpaces() {
        let history = [session("Push", daysAgo: 1, [ExerciseLog(name: "Bench  press ", sets: [LiftSet(weight: 60, reps: 8)])])]
        #expect(LiftSession.lastSets(for: "bench press", in: history) == [LiftSet(weight: 60, reps: 8)])
    }

    @Test func exercisesWithTheSameNameAcrossWorkoutsAreOne() {
        let workouts = [
            workout("Push", ["Bench press", "Dips"], made: 0),
            workout("Upper", ["bench press", "Rows"], made: 1),
        ]
        let sessions = [
            session("Push", daysAgo: 7, [ExerciseLog(name: "Bench press", sets: [LiftSet(weight: 55, reps: 8)])]),
            session("Upper", daysAgo: 2, [
                ExerciseLog(name: "BENCH PRESS", sets: [LiftSet(weight: 60, reps: 8)]),
                ExerciseLog(name: "Rows"),  // no sets: not an entry
            ]),
        ]
        let all = LiftExercises.all(workouts: workouts, sessions: sessions)

        #expect(all.map(\.key) == ["bench press", "dips", "rows"])  // done first, then never done by name
        let bench = all[0]
        #expect(bench.name == "BENCH PRESS")  // newest spelling
        #expect(bench.workouts == ["Push", "Upper"])
        #expect(bench.entries.map(\.workoutName) == ["Upper", "Push"])  // newest first
        #expect(bench.entries.map(\.sets) == [[LiftSet(weight: 60, reps: 8)], [LiftSet(weight: 55, reps: 8)]])
        #expect(all[2].entries.isEmpty && all[2].workouts == ["Upper"])
    }

    @Test func anExerciseAddedTwiceInASessionIsOneEntry() {
        let sessions = [session("Push", daysAgo: 0, [
            ExerciseLog(name: "Dips", sets: [LiftSet(weight: 0, reps: 12)]),
            ExerciseLog(name: "dips", sets: [LiftSet(weight: 0, reps: 10)]),
        ])]
        let dips = LiftExercises.all(workouts: [], sessions: sessions)
        #expect(dips.count == 1)
        #expect(dips[0].entries.map(\.sets) == [[LiftSet(weight: 0, reps: 12), LiftSet(weight: 0, reps: 10)]])
    }

    @Test func suggestionsPreferNamesStartingWithTheText() {
        let names = ["Incline bench", "Bench press", "Squat", "Dips"]
        #expect(LiftExercises.suggestions(for: "ben", from: names) == ["Bench press", "Incline bench"])
        #expect(LiftExercises.suggestions(for: "", from: names, excluding: ["squat"]) == ["Incline bench", "Bench press", "Dips"])
        #expect(LiftExercises.suggestions(for: "bench PRESS", from: names).isEmpty)  // exact match: nothing to suggest
    }

    @Test func renameChangesTheNameEverywhereAndMerges() throws {
        let push = workout("Push", ["Bench", "Bench press", "Dips"], made: 0)
        let upper = workout("Upper", ["Rows"], made: 1)
        let old = session("Push", daysAgo: 3, [
            ExerciseLog(name: "bench", sets: [LiftSet(weight: 60, reps: 8)]),
            ExerciseLog(name: "Dips", sets: [LiftSet(weight: 0, reps: 12)]),
        ])
        let changed = try LiftExercises.rename("bench", to: " Bench  press", workouts: [push, upper], sessions: [old])

        #expect(changed == 2)
        #expect(push.exercises == ["Bench press", "Dips"])  // merged: listed once
        #expect(upper.exercises == ["Rows"])
        #expect(old.exercises.map(\.name) == ["Bench press", "Dips"])
        #expect(old.exercises[0].sets == [LiftSet(weight: 60, reps: 8)])
        let all = LiftExercises.all(workouts: [push, upper], sessions: [old])
        #expect(all.first { $0.key == "bench press" }?.entries.count == 1)
        #expect(!all.contains { $0.key == "bench" })
    }

    @Test func renameLeavesUnreadableRecordsAlone() throws {
        let broken = workout("Broken", [], made: 0)
        broken.exercisesData = Data("not json".utf8)
        #expect(try LiftExercises.rename("bench", to: "Bench press", workouts: [broken], sessions: []) == 0)
        #expect(broken.exercisesData == Data("not json".utf8))
    }

    @Test func setsText() {
        #expect(LiftFormat.sets([LiftSet(weight: 60, reps: 8), LiftSet(weight: 0, reps: 12)]) == "60 kg × 8, 12 reps")
    }

    // MARK: Kinds: weight × reps, reps only, time

    private func draft(_ kind: LiftExerciseKind, last: [LiftSet] = [], rows: [SetRow]) -> ExerciseDraft {
        var draft = ExerciseDraft(log: ExerciseLog(name: "X"), kind: kind, last: last)
        draft.rows = rows
        return draft
    }

    @Test func timedSetsCountSecondsOnly() {
        let plank = draft(.time, last: [LiftSet(weight: 0, reps: 0, seconds: 45)], rows: [
            SetRow(seconds: "60"),
            SetRow(seconds: " "),  // typed, empty: takes last time's 45
            SetRow(seconds: "0"),  // zero doesn't count
            SetRow(),
        ])
        #expect(plank.log.sets == [LiftSet(weight: 0, reps: 0, seconds: 60)])
        #expect(plank.set(at: 1) == nil)  // no placeholder in row 2: last time had one set
        let withHint = draft(.time, last: [LiftSet(weight: 0, reps: 0, seconds: 45)], rows: [SetRow(seconds: " ")])
        #expect(withHint.set(at: 0) == LiftSet(weight: 0, reps: 0, seconds: 45))
    }

    @Test func repsOnlySetsIgnoreWeight() {
        let pullUps = draft(.reps, last: [LiftSet(weight: 0, reps: 9), LiftSet(weight: 0, reps: 8)], rows: [SetRow(weight: "20", reps: "10"), SetRow(reps: " ")])
        #expect(pullUps.log.sets == [LiftSet(weight: 0, reps: 10), LiftSet(weight: 0, reps: 8)])
    }

    @Test func placeholdersOnlyFromSetsOfTheSameKind() {
        let plank = draft(.time, last: [LiftSet(weight: 0, reps: 12)], rows: [SetRow(seconds: " ")])
        #expect(plank.hint(at: 0) == nil)
        #expect(plank.set(at: 0) == nil)
        let history = [
            session("Core", daysAgo: 1, [ExerciseLog(name: "Plank", sets: [LiftSet(weight: 0, reps: 12)])]),
            session("Core", daysAgo: 5, [ExerciseLog(name: "Plank", sets: [LiftSet(weight: 0, reps: 0, seconds: 40)])]),
        ]
        #expect(LiftSession.lastSets(for: "plank", kind: .time, in: history) == [LiftSet(weight: 0, reps: 0, seconds: 40)])
        #expect(LiftSession.lastSets(for: "plank", in: history) == [LiftSet(weight: 0, reps: 12)])
    }

    @Test func resumedTimedSetsComeBackFilledIn() {
        let log = ExerciseLog(name: "Plank", sets: [LiftSet(weight: 0, reps: 0, seconds: 50)])
        let resumed = ExerciseDraft(log: log, kind: .time, last: [])
        #expect(resumed.rows.map(\.seconds) == ["50"])
        #expect(resumed.log.sets == log.sets)
    }

    @Test func timedSetsAddNoVolumeAndShowSeconds() {
        let core = session("Core", daysAgo: 0, [ExerciseLog(name: "Plank", sets: [LiftSet(weight: 0, reps: 0, seconds: 45)])])
        #expect(core.volume == 0 && core.setCount == 1)
        #expect(LiftFormat.set(LiftSet(weight: 0, reps: 0, seconds: 45)) == "45 s")
    }

    @Test func setsWithoutSecondsSaveWithoutTheKey() throws {
        let json = String(decoding: try JSONEncoder().encode(LiftSet(weight: 60, reps: 8)), as: UTF8.self)
        #expect(!json.contains("seconds"))
    }

    @Test @MainActor func kindsAreByExerciseName() {
        let kinds = LiftExerciseKinds(file: nil)
        #expect(kinds.kind(for: "Plank") == .weightReps)  // default
        kinds.set(.time, for: "  plank ")
        #expect(kinds.kind(for: "PLANK") == .time)
        kinds.set(.weightReps, for: "Plank")
        #expect(kinds.kinds.isEmpty)  // the default isn't stored
    }

    @Test @MainActor func kindMovesWithARename() {
        let kinds = LiftExerciseKinds(file: nil)
        kinds.set(.time, for: "Plank")
        kinds.renamed(from: "plank", to: "Front plank")
        #expect(kinds.kind(for: "Front plank") == .time && kinds.kind(for: "Plank") == .weightReps)

        // Joining an exercise that has its own kind keeps that one.
        kinds.set(.reps, for: "Pull ups")
        kinds.set(.time, for: "Pull-ups")
        kinds.renamed(from: "pull-ups", to: "Pull ups")
        #expect(kinds.kind(for: "Pull ups") == .reps && kinds.kind(for: "Pull-ups") == .weightReps)
    }

    @Test @MainActor func kindsAreSavedToTheirFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "lift-kinds-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        LiftExerciseKinds(file: JSONFile(url: url, title: "test")).set(.reps, for: "Pull-ups")
        #expect(LiftExerciseKinds(file: JSONFile(url: url, title: "test")).kind(for: "pull-ups") == .reps)
    }

    @Test func durationShowsHoursAndMinutes() {
        let start = Date(timeIntervalSince1970: 0)
        let text = LiftFormat.duration(from: start, to: start.addingTimeInterval(3900))
        #expect(text.contains("1") && text.contains("5"))
        #expect(!LiftFormat.duration(from: start, to: start.addingTimeInterval(300)).contains("1"))
    }
}
