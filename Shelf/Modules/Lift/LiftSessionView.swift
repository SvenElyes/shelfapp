import SwiftData
import SwiftUI

/// Doing a workout: one row per exercise; the open one shows its sets as small boxes (kg + reps, reps, or seconds: the exercise's kind),
/// with last time's numbers as grey placeholders. A set counts once it's typed into, and is saved to the session right away.
struct LiftSessionView: View {
    let session: LiftSession

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var exercises: [ExerciseDraft]
    /// Only one exercise is open at a time.
    @State private var expanded: UUID?
    @State private var addingExercise = false
    @State private var confirmingDiscard = false
    @Query(sort: \LiftWorkout.createdAt) private var workouts: [LiftWorkout]
    @State private var saveError: String?
    @FocusState private var typing: Bool
    private let history: [LiftSession]

    /// `history`: finished sessions, where last time's sets come from.
    init(session: LiftSession, history: [LiftSession]) {
        self.session = session
        self.history = history
        let drafts = session.exercises.map { log in
            let kind = LiftExerciseKinds.shared.kind(for: log.name)
            return ExerciseDraft(log: log, kind: kind, last: LiftSession.lastSets(for: log.name, kind: kind, in: history))
        }
        _exercises = State(initialValue: drafts)
        _expanded = State(initialValue: drafts.first { $0.setCount == 0 }?.id)
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach($exercises) { $exercise in
                    Section {
                        header(exercise)
                        if expanded == exercise.id {
                            sets($exercise)
                        }
                    }
                }

                Section {
                    Button("Add exercise", systemImage: "plus") { addingExercise = true }
                }

                Section {
                    Button("Discard workout", systemImage: "trash", role: .destructive) { confirmingDiscard = true }
                }
            }
            .listSectionSpacing(.compact)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(session.workoutName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // The session stays in progress and can be resumed from the Lift screen.
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Finish", action: finish)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { typing = false }
                }
            }
            .sheet(isPresented: $addingExercise) {
                LiftAddExerciseSheet(
                    known: LiftExercises.all(workouts: workouts, sessions: history).map(\.name),
                    excluding: exercises.map(\.name),
                    add: addExercise
                )
            }
            .confirmationDialog("Discard this workout?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) {
                    context.delete(session)
                    try? context.save()
                    dismiss()
                }
                Button("Keep going", role: .cancel) {}
            } message: {
                Text("It won't be saved to history. A set counts once you type into it.")
            }
            .onChange(of: exercises) { save() }
            .alert("Not saved", isPresented: Binding { saveError != nil } set: { if !$0 { saveError = nil } }) {
                Button("OK") {}
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    private func header(_ exercise: ExerciseDraft) -> some View {
        Button {
            withAnimation { expanded = expanded == exercise.id ? nil : exercise.id }
        } label: {
            HStack {
                Text(exercise.name).font(.headline)
                Spacer()
                if exercise.setCount > 0 {
                    Text(exercise.setCount == 1 ? "1 set" : "\(exercise.setCount) sets").foregroundStyle(.secondary)
                    Image(systemName: "checkmark").foregroundStyle(.green)
                }
                Image(systemName: "chevron.down")
                    .font(.caption.bold())
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded == exercise.id ? 0 : -90))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func sets(_ exercise: Binding<ExerciseDraft>) -> some View {
        let kind = exercise.wrappedValue.kind
        HStack(spacing: 12) {
            Text("Set").frame(width: 28)
            switch kind {
            case .weightReps:
                Text("kg").frame(width: SetRowView.boxWidth)
                Text("Reps").frame(width: SetRowView.boxWidth)
            case .reps:
                Text("Reps").frame(width: SetRowView.boxWidth)
            case .time:
                Text("Seconds").frame(width: SetRowView.boxWidth)
            }
            Spacer()
        }
        .font(.caption.bold())
        .foregroundStyle(.secondary)

        ForEach(exercise.rows) { $row in
            let index = exercise.wrappedValue.rows.firstIndex { $0.id == row.id } ?? 0
            SetRowView(
                number: index + 1,
                kind: kind,
                row: $row,
                hint: exercise.wrappedValue.hint(at: index),
                counts: exercise.wrappedValue.set(at: index) != nil,
                typing: $typing
            )
        }
        .onDelete { exercise.wrappedValue.rows.remove(atOffsets: $0) }

        Button("Add set", systemImage: "plus") { exercise.wrappedValue.rows.append(SetRow()) }
    }

    private func addExercise(_ name: String) {
        let name = LiftExerciseName.cleaned(name)
        guard !name.isEmpty else { return }
        // Already in this workout: open it instead of adding it twice.
        if let existing = exercises.first(where: { LiftExerciseName.key($0.name) == LiftExerciseName.key(name) }) {
            expanded = existing.id
            return
        }
        let kind = LiftExerciseKinds.shared.kind(for: name)
        let draft = ExerciseDraft(log: ExerciseLog(name: name), kind: kind, last: LiftSession.lastSets(for: name, kind: kind, in: history))
        exercises.append(draft)
        expanded = draft.id
    }

    /// Writes the sets typed so far to the session, so nothing is lost if the app is closed mid-workout.
    private func save() {
        do {
            try session.setExercises(exercises.map(\.log))
            try context.save()
        } catch {
            // Saves run on every keystroke; say it once, not per key.
            if saveError == nil { saveError = error.localizedDescription }
        }
    }

    private func finish() {
        let logs = exercises.map(\.log).filter { !$0.sets.isEmpty }
        // Nothing to save: ask instead of silently throwing the workout away.
        guard !logs.isEmpty else { return confirmingDiscard = true }
        do {
            try session.setExercises(logs)
            session.endDate = .now
            try context.save()
        } catch {
            saveError = error.localizedDescription
            return
        }
        dismiss()
    }
}

/// Pick one of your exercises, or type a new one.
private struct LiftAddExerciseSheet: View {
    let known: [String]
    let excluding: [String]
    let add: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind = LiftExerciseKind.weightReps
    @FocusState private var typing: Bool

    var body: some View {
        let picks = LiftExercises.suggestions(for: name, from: known, excluding: excluding, limit: 100)
        NavigationStack {
            List {
                Section {
                    TextField("Name", text: $name)
                        .focused($typing)
                        .submitLabel(.done)
                        .onSubmit { addTyped() }
                    Picker("Kind", selection: $kind) {
                        ForEach(LiftExerciseKind.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                // A name that's already an exercise shows its kind.
                .onChange(of: name) { kind = LiftExerciseKinds.shared.kind(for: name) }
                if !picks.isEmpty {
                    Section("Your exercises") {
                        ForEach(picks, id: \.self) { pick in
                            Button(pick) { choose(pick) }
                        }
                    }
                }
            }
            .navigationTitle("Add exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", action: addTyped)
                        .disabled(LiftExerciseName.key(name).isEmpty)
                }
            }
            .onAppear { typing = true }
        }
        .presentationDetents([.medium, .large])
    }

    /// The typed name, with the kind picked here.
    private func addTyped() {
        guard !LiftExerciseName.key(name).isEmpty else { return }
        LiftExerciseKinds.shared.set(kind, for: name)
        choose(name)
    }

    /// A listed exercise keeps the kind it has.
    private func choose(_ pick: String) {
        guard !LiftExerciseName.key(pick).isEmpty else { return }
        add(pick)
        dismiss()
    }
}

/// One set row as typed: text, so an empty box can show last time's number as its placeholder.
struct SetRow: Identifiable, Hashable {
    var id = UUID()
    var weight = ""
    var reps = ""
    var seconds = ""

    var isTyped: Bool { !weight.isEmpty || !reps.isEmpty || !seconds.isEmpty }
}

/// An exercise while it's being done.
struct ExerciseDraft: Identifiable, Hashable {
    let id: UUID
    var name: String
    /// Which boxes its rows have: kg + reps, reps, or seconds.
    let kind: LiftExerciseKind
    var rows: [SetRow]
    /// Last time's sets, shown as grey placeholders row by row.
    let last: [LiftSet]

    /// Logged sets come back filled in; empty rows are added up to last time's set count (at least one).
    init(log: ExerciseLog, kind: LiftExerciseKind = .weightReps, last: [LiftSet]) {
        id = log.id
        name = log.name
        self.kind = kind
        self.last = last
        rows = log.sets.map { set in
            if let seconds = set.seconds { return SetRow(seconds: "\(seconds)") }
            return SetRow(weight: LiftFormat.weight(set.weight), reps: "\(set.reps)")
        }
        while rows.count < max(last.count, 1) { rows.append(SetRow()) }
    }

    var setCount: Int { rows.indices.filter { set(at: $0) != nil }.count }

    func hint(at index: Int) -> LiftSet? {
        guard last.indices.contains(index), kind.fits(last[index]) else { return nil }
        return last[index]
    }

    /// The row's set once something is typed into it, with an empty box taking last time's number.
    /// Nil without any reps (or seconds, for a timed exercise).
    func set(at index: Int) -> LiftSet? {
        let row = rows[index], hint = hint(at: index)
        guard row.isTyped else { return nil }
        switch kind {
        case .time:
            guard let seconds = Self.whole(row.seconds) ?? hint?.seconds, seconds > 0 else { return nil }
            return LiftSet(weight: 0, reps: 0, seconds: seconds)
        case .reps:
            guard let reps = Self.whole(row.reps) ?? hint?.reps, reps > 0 else { return nil }
            return LiftSet(weight: 0, reps: reps)
        case .weightReps:
            guard let reps = Self.whole(row.reps) ?? hint?.reps, reps > 0 else { return nil }
            return LiftSet(weight: LiftFormat.number(row.weight) ?? hint?.weight ?? 0, reps: reps)
        }
    }

    private static func whole(_ text: String) -> Int? {
        Int(text.trimmingCharacters(in: .whitespaces))
    }

    /// Typed sets only; rows still showing just the placeholders don't count.
    var log: ExerciseLog {
        ExerciseLog(id: id, name: name, sets: rows.indices.compactMap(set(at:)))
    }
}

private struct SetRowView: View {
    static let boxWidth: CGFloat = 72

    let number: Int
    let kind: LiftExerciseKind
    @Binding var row: SetRow
    let hint: LiftSet?
    /// Typed in with enough to count as a set.
    let counts: Bool
    var typing: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 12) {
            Text("\(number)")
                .font(.subheadline.bold())
                .foregroundStyle(.secondary)
                .frame(width: 28)
            switch kind {
            case .weightReps:
                box($row.weight, hint: hint.map { LiftFormat.weight($0.weight) }, keyboard: .decimalPad)
                box($row.reps, hint: hint.map { "\($0.reps)" }, keyboard: .numberPad)
            case .reps:
                box($row.reps, hint: hint.map { "\($0.reps)" }, keyboard: .numberPad)
            case .time:
                box($row.seconds, hint: hint?.seconds.map { "\($0)" }, keyboard: .numberPad)
            }
            Spacer()
        }
        .listRowBackground(counts ? Color.green.opacity(0.12) : nil)
    }

    private func box(_ text: Binding<String>, hint: String?, keyboard: UIKeyboardType) -> some View {
        TextField("", text: text, prompt: Text(hint ?? ""))
            .keyboardType(keyboard)
            .multilineTextAlignment(.center)
            .monospacedDigit()
            .focused(typing)
            .padding(.vertical, 6)
            .frame(width: Self.boxWidth)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
    }
}
