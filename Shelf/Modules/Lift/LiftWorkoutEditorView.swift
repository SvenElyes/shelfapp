import SwiftData
import SwiftUI

/// Create or edit a workout template. Edits a draft; nothing is stored until Save.
struct LiftWorkoutEditorView: View {
    let workout: LiftWorkout?

    private struct Item: Identifiable {
        var id = UUID()
        var name = ""
    }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var exercises: [Item]
    @FocusState private var focused: UUID?
    @State private var saveError: String?

    init(workout: LiftWorkout?) {
        self.workout = workout
        _name = State(initialValue: workout?.name ?? "")
        _exercises = State(initialValue: (workout?.exercises ?? []).map { Item(name: $0) })
    }

    private var cleaned: [String] {
        exercises.map { $0.name.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        Form {
            Section {
                TextField("Name, e.g. Push day", text: $name)
            }

            Section {
                ForEach($exercises) { $item in
                    TextField("Exercise, e.g. Bench press", text: $item.name)
                        .focused($focused, equals: item.id)
                        .submitLabel(.next)
                        .onSubmit(addExercise)
                }
                .onDelete { exercises.remove(atOffsets: $0) }
                .onMove { exercises.move(fromOffsets: $0, toOffset: $1) }

                Button("Add exercise", systemImage: "plus", action: addExercise)
            } header: {
                Text("Exercises")
            } footer: {
                Text("Hold and drag to reorder.")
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
        dismiss()
    }
}
