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

    @Test func durationShowsHoursAndMinutes() {
        let start = Date(timeIntervalSince1970: 0)
        let text = LiftFormat.duration(from: start, to: start.addingTimeInterval(3900))
        #expect(text.contains("1") && text.contains("5"))
        #expect(!LiftFormat.duration(from: start, to: start.addingTimeInterval(300)).contains("1"))
    }
}
