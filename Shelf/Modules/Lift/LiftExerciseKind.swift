import Foundation
import Observation
import SwiftUI

/// How an exercise is logged. Belongs to the exercise (by name), so it's the same in every workout.
enum LiftExerciseKind: String, Codable, CaseIterable, Identifiable {
    /// Bench press: kg and reps. The default.
    case weightReps = "weight"
    /// Pull-ups: reps only.
    case reps
    /// Plank: seconds only.
    case time

    var id: Self { self }

    var title: String {
        switch self {
        case .weightReps: "kg × reps"
        case .reps: "Reps"
        case .time: "Time"
        }
    }

    var icon: String {
        switch self {
        case .weightReps: "scalemass"
        case .reps: "number"
        case .time: "timer"
        }
    }

    /// Whether a set logged earlier can be this kind's grey placeholder: a timed set only for time, and the other way round.
    func fits(_ set: LiftSet) -> Bool {
        (self == .time) == (set.seconds != nil)
    }
}

/// Each exercise's kind, by `LiftExerciseName.key`. Exercises that aren't listed are `weightReps`.
/// Saved in `Application Support/Lift/exercise-kinds.json`.
@MainActor @Observable
final class LiftExerciseKinds {
    static let shared = LiftExerciseKinds(file: JSONFile(
        url: URL.applicationSupportDirectory.appending(path: "Lift/exercise-kinds.json"),
        title: "which Lift exercises are timed or reps only"
    ))

    private let file: JSONFile<[String: LiftExerciseKind]>?
    private(set) var kinds: [String: LiftExerciseKind]

    /// `file` nil: kept in memory only (tests).
    init(file: JSONFile<[String: LiftExerciseKind]>?) {
        self.file = file
        kinds = file?.load() ?? [:]
    }

    func kind(for name: String) -> LiftExerciseKind {
        kinds[LiftExerciseName.key(name)] ?? .weightReps
    }

    func set(_ kind: LiftExerciseKind, for name: String) {
        let key = LiftExerciseName.key(name)
        guard !key.isEmpty, self.kind(for: name) != kind else { return }
        kinds[key] = kind == .weightReps ? nil : kind
        file?.save(kinds)
    }

    /// After `LiftExercises.rename`: the kind moves to the new name. When it joins an exercise that already has a kind, that one is kept.
    func renamed(from oldKey: String, to newName: String) {
        let newKey = LiftExerciseName.key(newName)
        guard !newKey.isEmpty, newKey != oldKey, let kind = kinds.removeValue(forKey: oldKey) else { return }
        if kinds[newKey] == nil { kinds[newKey] = kind }
        file?.save(kinds)
    }
}

/// A small menu showing an exercise's kind, to change it.
struct LiftKindMenu: View {
    @Binding var kind: LiftExerciseKind

    var body: some View {
        Menu {
            Picker("Kind", selection: $kind) {
                ForEach(LiftExerciseKind.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
            }
        } label: {
            // Explicit icon + text: inside a Form, a Label here is cut down to its icon.
            HStack(spacing: 4) {
                Image(systemName: kind.icon)
                Text(kind.title)
            }
            .font(.caption)
            .foregroundStyle(.tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
    }
}
