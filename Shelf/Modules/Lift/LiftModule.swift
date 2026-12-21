import SwiftData
import SwiftUI

/// Strength workouts: templates of exercises, sessions logged set by set, and history.
struct LiftModule: AppModule {
    let id = "lift"
    let name = "Lift"
    let icon = "dumbbell.fill"
    let tint = Color.indigo

    var rootView: AnyView { AnyView(LiftTabsView().modelContainer(Self.container)) }

    /// Own named store, so other modules' SwiftData models never share a file with these.
    static let container = StoreOpener.open(
        "Lift", title: "your Lift workouts", schema: LiftSchemaV1.self, migrationPlan: LiftMigrationPlan.self
    )
}

/// Tabs at the bottom: Workouts, History, Exercises.
struct LiftTabsView: View {
    var body: some View {
        TabView {
            Tab("Workouts", systemImage: "dumbbell") { LiftHomeView() }
            Tab("History", systemImage: "clock") { LiftHistoryView() }
            Tab("Exercises", systemImage: "list.bullet") { LiftExercisesView() }
        }
    }
}

struct LiftHomeView: View {
    @Query(sort: \LiftWorkout.createdAt) private var workouts: [LiftWorkout]
    @Query(sort: \LiftSession.date, order: .reverse) private var sessions: [LiftSession]
    @Environment(\.modelContext) private var context
    @State private var activeSession: LiftSession?
    @State private var editingWorkout: LiftWorkout?

    private var finished: [LiftSession] { sessions.filter { $0.endDate != nil } }
    private var inProgress: LiftSession? { sessions.first { $0.endDate == nil } }

    var body: some View {
        List {
            if let inProgress {
                Section {
                    Button {
                        activeSession = inProgress
                    } label: {
                        Label("Resume \(inProgress.workoutName)", systemImage: "play.fill")
                    }
                    .disabled(!inProgress.isReadable)
                    if !inProgress.isReadable {
                        // Keeps its data (nothing is deleted) and frees Start for a new workout.
                        Button("Move to history", systemImage: "tray.and.arrow.down") {
                            inProgress.endDate = .now
                            try? context.save()
                        }
                    }
                } footer: {
                    if inProgress.isReadable {
                        Text("Started \(inProgress.date.formatted(date: .omitted, time: .shortened))")
                    } else {
                        Text("Couldn't read this workout's sets, so it can't be resumed.")
                    }
                }
            }

            Section("Workouts") {
                // Two separate buttons per row (edit, start); a NavigationLink row would swallow the Start tap.
                ForEach(workouts) { workout in
                    HStack {
                        Button {
                            editingWorkout = workout
                        } label: {
                            VStack(alignment: .leading) {
                                Text(workout.name.isEmpty ? "Untitled" : workout.name)
                                if workout.isReadable {
                                    Text(workout.exercises.joined(separator: ", "))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                } else {
                                    Text("Couldn't read its exercises. Swipe to delete.").font(.caption).foregroundStyle(.red)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .disabled(!workout.isReadable)

                        Button("Start", systemImage: "play.fill") { start(workout) }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .disabled(workout.exercises.isEmpty || inProgress != nil)
                    }
                }
                .onDelete { $0.map { workouts[$0] }.forEach(context.delete) }

                NavigationLink {
                    // Pushed screens don't inherit this view's model context, so hand it over explicitly.
                    LiftWorkoutEditorView(workout: nil).modelContext(context)
                } label: {
                    Label("New workout", systemImage: "plus")
                }
            }
        }
        .navigationDestination(item: $editingWorkout) { LiftWorkoutEditorView(workout: $0).modelContext(context) }
        .fullScreenCover(item: $activeSession) { LiftSessionView(session: $0, history: finished).modelContext(context) }
    }

    private func start(_ workout: LiftWorkout) {
        let session = LiftSession(workoutName: workout.name, exercises: workout.exercises.map { ExerciseLog(name: $0) })
        context.insert(session)
        try? context.save()
        activeSession = session
    }
}

/// Finished sessions, newest first.
struct LiftHistoryView: View {
    @Query(filter: #Predicate<LiftSession> { $0.endDate != nil }, sort: \LiftSession.date, order: .reverse)
    private var finished: [LiftSession]
    @Environment(\.modelContext) private var context

    var body: some View {
        List {
            if finished.isEmpty {
                Text("No workouts done yet").foregroundStyle(.secondary)
            }
            ForEach(finished) { session in
                NavigationLink {
                    LiftSessionDetailView(session: session)
                } label: {
                    SessionRow(session: session)
                }
            }
            .onDelete { $0.map { finished[$0] }.forEach(context.delete) }
        }
    }
}

private struct SessionRow: View {
    let session: LiftSession

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(session.date, format: .dateTime.weekday().day().month().hour().minute())
                Spacer()
                Text(session.workoutName).bold()
            }
            if session.isReadable {
                Text("\(session.exercises.count) exercises · \(session.setCount) sets · \(LiftFormat.volume(session.volume))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Couldn't read its sets.").font(.caption).foregroundStyle(.red)
            }
        }
    }
}
