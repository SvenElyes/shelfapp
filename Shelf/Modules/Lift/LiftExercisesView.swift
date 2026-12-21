import SwiftData
import SwiftUI

/// Every exercise from the workouts and finished sessions; exercises with the same name are one.
struct LiftExercisesView: View {
    @Query(sort: \LiftWorkout.createdAt) private var workouts: [LiftWorkout]
    @Query(filter: #Predicate<LiftSession> { $0.endDate != nil }, sort: \LiftSession.date, order: .reverse)
    private var finished: [LiftSession]
    @Environment(\.modelContext) private var context

    var body: some View {
        let exercises = LiftExercises.all(workouts: workouts, sessions: finished)
        List {
            if exercises.isEmpty {
                Text("No exercises yet. Add some to a workout.").foregroundStyle(.secondary)
            }
            ForEach(exercises) { exercise in
                NavigationLink {
                    // Pushed screens don't inherit this view's model context, so hand it over explicitly.
                    LiftExerciseDetailView(key: exercise.key).modelContext(context)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(exercise.name)
                        if let last = exercise.entries.first {
                            Text("\(last.date.formatted(.relative(presentation: .named))) · \(LiftFormat.sets(last.sets))")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        } else {
                            Text("Not done yet").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

/// One exercise's history: every session that logged it, with each set's weight and reps.
struct LiftExerciseDetailView: View {
    /// `LiftExerciseName.key`; changes when the exercise is renamed.
    @State var key: String

    @Query(sort: \LiftWorkout.createdAt) private var workouts: [LiftWorkout]
    @Query(sort: \LiftSession.date, order: .reverse) private var sessions: [LiftSession]
    @Environment(\.modelContext) private var context
    @State private var renaming = false
    @State private var newName = ""
    @State private var merging: String?
    @State private var saveError: String?

    private var all: [ExerciseSummary] {
        LiftExercises.all(workouts: workouts, sessions: sessions.filter { $0.endDate != nil })
    }

    var body: some View {
        let summaries = all
        let exercise = summaries.first { $0.key == key }
        List {
            if let exercise {
                Section {
                    Picker("Kind", selection: Binding {
                        LiftExerciseKinds.shared.kind(for: exercise.name)
                    } set: {
                        LiftExerciseKinds.shared.set($0, for: exercise.name)
                    }) {
                        ForEach(LiftExerciseKind.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                    }
                    LabeledContent("In workouts", value: exercise.workouts.isEmpty ? "None" : exercise.workouts.joined(separator: ", "))
                    LabeledContent("Times done", value: "\(exercise.entries.count)")
                }
                if exercise.entries.isEmpty {
                    Text("No sets logged yet").foregroundStyle(.secondary)
                }
                ForEach(exercise.entries) { entry in
                    Section {
                        ForEach(Array(entry.sets.enumerated()), id: \.offset) { index, set in
                            HStack {
                                Text("\(index + 1)").foregroundStyle(.secondary).frame(width: 24, alignment: .leading)
                                Text(LiftFormat.set(set)).monospacedDigit()
                            }
                        }
                    } header: {
                        Text("\(entry.date.formatted(.dateTime.weekday().day().month().year())) · \(entry.workoutName)")
                    }
                }
            } else {
                Text("This exercise isn't in any workout or session anymore.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(exercise?.name ?? "Exercise")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let exercise {
                Button("Rename") {
                    newName = exercise.name
                    renaming = true
                }
            }
        }
        .alert("Rename exercise", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") { rename(checking: summaries) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Changes the name in every workout and past session.")
        }
        .confirmationDialog(
            "\(merging ?? "") already exists", isPresented: Binding { merging != nil } set: { if !$0 { merging = nil } },
            titleVisibility: .visible
        ) {
            Button("Make them one") { apply() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Both histories will show up together under \(merging ?? "").")
        }
        .alert("Not renamed", isPresented: Binding { saveError != nil } set: { if !$0 { saveError = nil } }) {
            Button("OK") {}
        } message: {
            Text(saveError ?? "")
        }
    }

    private func rename(checking summaries: [ExerciseSummary]) {
        let newKey = LiftExerciseName.key(newName)
        guard !newKey.isEmpty else { return }
        // Renaming onto another exercise joins the two: ask first.
        if newKey != key, let other = summaries.first(where: { $0.key == newKey }) {
            merging = other.name
        } else {
            apply()
        }
    }

    private func apply() {
        do {
            try LiftExercises.rename(key, to: newName, workouts: workouts, sessions: sessions)
            try context.save()
            LiftExerciseKinds.shared.renamed(from: key, to: newName)
            key = LiftExerciseName.key(newName)
        } catch {
            context.rollback()
            saveError = error.localizedDescription
        }
    }
}
