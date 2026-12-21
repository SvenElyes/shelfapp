import Foundation

/// Exercises have no record of their own: two exercises with the same name (by `key`) are the same exercise,
/// in any workout and any session. Renaming one (`LiftExercises.rename`) changes that name everywhere.
enum LiftExerciseName {
    /// What names are compared by: "  Bench  Press " → "bench press".
    static func key(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// The name as it's saved: trimmed, single spaces, spelling kept. "  Bench  Press " → "Bench Press".
    static func cleaned(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// One session's sets of an exercise.
struct ExerciseEntry: Identifiable, Hashable {
    let date: Date
    let workoutName: String
    let sets: [LiftSet]

    var id: Date { date }
}

/// Everything about one exercise, gathered from workouts and finished sessions.
struct ExerciseSummary: Identifiable, Hashable {
    let key: String
    /// The newest spelling: from the latest session that logged it, else from the first workout that has it.
    let name: String
    /// Newest first; only sessions with at least one set of it.
    let entries: [ExerciseEntry]
    /// Workouts that have this exercise, in the order they were made.
    let workouts: [String]

    var id: String { key }
    var lastDate: Date? { entries.first?.date }
}

enum LiftExercises {
    /// Every exercise in `workouts` and `sessions` (pass finished sessions), the most recently done first,
    /// then the never-done ones by name. Records whose data can't be read are left out.
    static func all(workouts: [LiftWorkout], sessions: [LiftSession]) -> [ExerciseSummary] {
        var names: [String: String] = [:]
        var entries: [String: [ExerciseEntry]] = [:]
        var usedIn: [String: [String]] = [:]

        for session in sessions.sorted(by: { $0.date > $1.date }) {
            // A session can have the same exercise twice (added again mid-workout): one entry with all its sets.
            var sets: [String: [LiftSet]] = [:]
            var order: [String] = []
            for log in session.exercises where !log.sets.isEmpty {
                let key = LiftExerciseName.key(log.name)
                guard !key.isEmpty else { continue }
                if sets[key] == nil { order.append(key) }
                sets[key, default: []] += log.sets
                if names[key] == nil { names[key] = LiftExerciseName.cleaned(log.name) }
            }
            for key in order {
                entries[key, default: []].append(ExerciseEntry(date: session.date, workoutName: session.workoutName, sets: sets[key]!))
            }
        }

        for workout in workouts.sorted(by: { $0.createdAt < $1.createdAt }) {
            for name in workout.exercises {
                let key = LiftExerciseName.key(name)
                guard !key.isEmpty else { continue }
                if names[key] == nil { names[key] = LiftExerciseName.cleaned(name) }
                let title = workout.name.isEmpty ? "Untitled" : workout.name
                if !(usedIn[key] ?? []).contains(title) { usedIn[key, default: []].append(title) }
            }
        }

        let summaries = names.map { key, name in
            ExerciseSummary(key: key, name: name, entries: entries[key] ?? [], workouts: usedIn[key] ?? [])
        }
        return summaries.sorted { a, b in
            switch (a.lastDate, b.lastDate) {
            case let (x?, y?): x > y
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }

    /// Known names that contain `text` (any case), for picking instead of typing a new spelling.
    /// Those starting with it come first; ones in `excluding` (by key) and an exact match are left out.
    static func suggestions(for text: String, from names: [String], excluding: [String] = [], limit: Int = 5) -> [String] {
        let query = LiftExerciseName.key(text)
        let taken = Set(excluding.map(LiftExerciseName.key))
        let matching = names.filter { name in
            let key = LiftExerciseName.key(name)
            return !taken.contains(key) && key != query && (query.isEmpty || key.contains(query))
        }
        let starting = matching.filter { LiftExerciseName.key($0).hasPrefix(query) }
        let rest = matching.filter { !LiftExerciseName.key($0).hasPrefix(query) }
        return Array((starting + rest).prefix(limit))
    }

    /// Gives the exercise with this key a new name in every workout and session. If the new name is another
    /// exercise's, the two become one (a workout then lists it once). Records that can't be read are left alone.
    /// Returns how many workouts and sessions changed; nothing is saved here.
    @discardableResult
    static func rename(_ key: String, to newName: String, workouts: [LiftWorkout], sessions: [LiftSession]) throws -> Int {
        let newName = LiftExerciseName.cleaned(newName)
        guard !newName.isEmpty else { return 0 }
        var changed = 0

        for workout in workouts where workout.isReadable {
            let old = workout.exercises
            guard old.contains(where: { LiftExerciseName.key($0) == key }) else { continue }
            var seen = Set<String>()
            let renamed = old
                .map { LiftExerciseName.key($0) == key ? newName : $0 }
                .filter { seen.insert(LiftExerciseName.key($0)).inserted }
            guard renamed != old else { continue }
            try workout.setExercises(renamed)
            changed += 1
        }

        for session in sessions where session.isReadable {
            let old = session.exercises
            guard old.contains(where: { LiftExerciseName.key($0.name) == key && $0.name != newName }) else { continue }
            try session.setExercises(old.map { log in
                var log = log
                if LiftExerciseName.key(log.name) == key { log.name = newName }
                return log
            })
            changed += 1
        }
        return changed
    }
}
