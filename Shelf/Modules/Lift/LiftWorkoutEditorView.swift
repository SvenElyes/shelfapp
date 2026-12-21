import SwiftData
import SwiftUI

/// Create or edit a workout template. Edits a draft; nothing is stored until Save.
struct LiftWorkoutEditorView: View {
    let workout: LiftWorkout?

    private struct Item: Identifiable {
        var id = UUID()
        var name = ""
        /// Picked here; nil shows (and keeps) the kind the exercise already has.
        var kind: LiftExerciseKind?
    }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var exercises: [Item]
    @FocusState private var focused: UUID?
    @State private var saveError: String?
    @Query(sort: \LiftWorkout.createdAt) private var workouts: [LiftWorkout]
    @Query(filter: #Predicate<LiftSession> { $0.endDate != nil }, sort: \LiftSession.date, order: .reverse)
    private var finished: [LiftSession]

    init(workout: LiftWorkout?) {
        self.workout = workout
        _name = State(initialValue: workout?.name ?? "")
        _exercises = State(initialValue: (workout?.exercises ?? []).map { Item(name: $0) })
    }

    /// Names to save: trimmed, without empty rows, each exercise once (same name = same exercise).
    private var cleaned: [String] {
        var seen = Set<String>()
        return exercises.map { LiftExerciseName.cleaned($0.name) }
            .filter { !$0.isEmpty && seen.insert(LiftExerciseName.key($0)).inserted }
    }

    /// Exercise names already used in workouts and sessions, most recently done first.
    private var known: [String] {
        LiftExercises.all(workouts: workouts, sessions: finished).map(\.name)
    }

    var body: some View {
        Form {
            Section {
                TextField("Name, e.g. Push day", text: $name)
            }

            Section {
                ForEach($exercises) { $item in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            TextField("Exercise, e.g. Bench press", text: $item.name)
                                .focused($focused, equals: item.id)
                                .submitLabel(.next)
                                .onSubmit(addExercise)
                            LiftKindMenu(kind: Binding {
                                item.kind ?? LiftExerciseKinds.shared.kind(for: item.name)
                            } set: {
                                item.kind = $0
                            })
                        }
                        // Same name = same exercise, so offer the names already in use while typing.
                        if focused == item.id {
                            let others = exercises.filter { $0.id != item.id }.map(\.name)
                            ExerciseSuggestionChips(
                                names: LiftExercises.suggestions(for: item.name, from: known, excluding: others)
                            ) { picked in
                                item.name = picked
                                item.kind = nil  // an existing exercise keeps its kind
                                if exercises.last?.id == item.id { addExercise() } else { focused = nil }
                            }
                        }
                    }
                }
                .onDelete { exercises.remove(atOffsets: $0) }
                .onMove { exercises.move(fromOffsets: $0, toOffset: $1) }

                Button("Add exercise", systemImage: "plus", action: addExercise)
            } header: {
                Text("Exercises")
            } footer: {
                Text("Hold and drag to reorder. The kind (kg × reps, reps or time) belongs to the exercise, so it's the same in every workout.")
            }
        }
        .navigationTitle(workout == nil ? "New workout" : "Edit workout")
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save).disabled(cleaned.isEmpty)
            }
        }
        .onAppear { if exercises.isEmpty { addExercise() } }
        .alert("Not saved", isPresented: Binding { saveError != nil } set: { if !$0 { saveError = nil } }) {
            Button("OK") {}
        } message: {
            Text(saveError ?? "")
        }
    }

    private func addExercise() {
        let item = Item()
        exercises.append(item)
        focused = item.id
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let workout {
            do {
                try workout.setExercises(cleaned)
            } catch {
                saveError = error.localizedDescription
                return
            }
            workout.name = trimmed
        } else {
            context.insert(LiftWorkout(name: trimmed, exercises: cleaned))
        }
        try? context.save()
        // Kinds picked here apply to the exercise everywhere.
        for item in exercises {
            if let kind = item.kind { LiftExerciseKinds.shared.set(kind, for: item.name) }
        }
        dismiss()
    }
}

/// Existing exercise names to tap instead of typing a new spelling.
struct ExerciseSuggestionChips: View {
    let names: [String]
    let pick: (String) -> Void

    var body: some View {
        if !names.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(names, id: \.self) { name in
                        Button(name) { pick(name) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
        }
    }
}
