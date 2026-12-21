import Foundation
import SwiftData

/// A workout template: just a name and exercise names. Sets only exist once they're logged in a session.
@Model
final class LiftWorkout {
    var name: String
    var createdAt: Date
    // Stored as JSON so the order round-trips exactly.
    /// Not private only so tests can store unreadable data. Change it through `setExercises`.
    var exercisesData: Data

    init(name: String, exercises: [String]) {
        self.name = name
        self.createdAt = .now
        self.exercisesData = (try? JSONEncoder().encode(exercises)) ?? Data()
    }

    /// For showing. Empty if the saved list can't be read (`isReadable` is then false).
    var exercises: [String] { (try? decodedExercises()) ?? [] }

    /// False when the saved exercises can't be read. The workout can then only be deleted, never changed.
    var isReadable: Bool { (try? decodedExercises()) != nil }

    /// Replaces the exercises. Refuses if the saved ones can't be read, so they're never overwritten.
    func setExercises(_ exercises: [String]) throws {
        guard isReadable else { throw StoredDataError(what: "this workout's exercises") }
        exercisesData = try JSONEncoder().encode(exercises)
    }

    private func decodedExercises() throws -> [String] {
        try JSONDecoder().decode([String].self, from: exercisesData)
    }
}

struct LiftSet: Codable, Hashable {
    /// Kilograms; 0 means bodyweight.
    var weight: Double
    /// 0 for a timed set.
    var reps: Int
    /// Set for a timed set (plank): how long it was held. Nil for every set logged by weight or reps (and all sets from before this existed).
    var seconds: Int? = nil
}

struct ExerciseLog: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var sets: [LiftSet] = []
}

/// One time a workout was done. Saved after every set, so a session survives the app being closed;
/// `endDate` is nil while it's still in progress.
@Model
final class LiftSession {
    var date: Date
    var endDate: Date?
    var workoutName: String
    /// Not private only so tests can store unreadable data. Change it through `setExercises`.
    var exercisesData: Data

    init(workoutName: String, exercises: [ExerciseLog]) {
        self.date = .now
        self.workoutName = workoutName
        self.exercisesData = (try? JSONEncoder().encode(exercises)) ?? Data()
    }

    /// For showing. Empty if the saved sets can't be read (`isReadable` is then false).
    var exercises: [ExerciseLog] { (try? decodedExercises()) ?? [] }

    /// False when the saved exercises and sets can't be read. The session can then only be deleted, never changed.
    var isReadable: Bool { (try? decodedExercises()) != nil }

    /// Replaces the exercises and sets. Refuses if the saved ones can't be read, so they're never overwritten.
    func setExercises(_ exercises: [ExerciseLog]) throws {
        guard isReadable else { throw StoredDataError(what: "this workout's sets") }
        exercisesData = try JSONEncoder().encode(exercises)
    }

    private func decodedExercises() throws -> [ExerciseLog] {
        try JSONDecoder().decode([ExerciseLog].self, from: exercisesData)
    }

    var setCount: Int { exercises.reduce(0) { $0 + $1.sets.count } }
    var volume: Double { exercises.flatMap(\.sets).reduce(0) { $0 + $1.weight * Double($1.reps) } }

    /// The sets of the most recent session in `history` that logged this exercise (same `LiftExerciseName.key`).
    /// With `kind`, only sets that fit it count (after an exercise was switched to timed, its old rep sets aren't last time's).
    static func lastSets(for name: String, kind: LiftExerciseKind? = nil, in history: [LiftSession]) -> [LiftSet] {
        let key = LiftExerciseName.key(name)
        for session in history.sorted(by: { $0.date > $1.date }) {
            for log in session.exercises where LiftExerciseName.key(log.name) == key {
                let sets = kind.map { kind in log.sets.filter(kind.fits) } ?? log.sets
                if !sets.isEmpty { return sets }
            }
        }
        return []
    }
}

enum LiftFormat {
    /// "40" or "42.5" (in the phone's number format).
    static func weight(_ kg: Double) -> String {
        kg.formatted(.number.precision(.fractionLength(0...2)))
    }

    /// Accepts a decimal comma as well as a point.
    static func number(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacing(",", with: "."))
    }

    /// "40 kg × 8", "8 reps" for bodyweight, "45 s" for a timed set.
    static func set(_ set: LiftSet) -> String {
        if let seconds = set.seconds { return "\(seconds) s" }
        return set.weight > 0 ? "\(weight(set.weight)) kg × \(set.reps)" : "\(set.reps) reps"
    }

    /// "60 kg × 8, 62.5 kg × 6, 12 reps".
    static func sets(_ sets: [LiftSet]) -> String {
        sets.map(set).joined(separator: ", ")
    }

    static func volume(_ kg: Double) -> String {
        "\(Int(kg.rounded()).formatted()) kg"
    }

    /// "1 hr, 5 min".
    static func duration(from start: Date, to end: Date) -> String {
        Duration.seconds(end.timeIntervalSince(start)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}
