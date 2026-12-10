import SwiftData
import SwiftUI

/// Create or edit a workout. Edits a draft; nothing is stored until Save.
struct PlanEditorView: View {
    let plan: RunPlan?

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var steps: [PlanStep]
    @State private var saveError: String?

    init(plan: RunPlan?) {
        self.plan = plan
        _name = State(initialValue: plan?.name ?? "")
        _steps = State(initialValue: plan?.steps ?? [.run()])
    }

    var body: some View {
        Form {
            Section {
                TextField("Name, e.g. Intervals Tuesday", text: $name)
            }

            Section {
                ForEach($steps) { $step in
                    NavigationLink {
                        StepEditorView(step: $step)
                    } label: {
                        Label(step.summary, systemImage: step.kind == .run ? "figure.run" : "pause.circle")
                    }
                    .swipeActions(edge: .leading) {
                        Button("Duplicate") { duplicate(step) }.tint(.blue)
                    }
                }
                .onDelete { steps.remove(atOffsets: $0) }
                .onMove { steps.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                Text("Steps")
            } footer: {
                Text("Hold and drag to reorder. Swipe right to duplicate.")
            }

            Section {
                Button("Add run", systemImage: "figure.run") {
                    steps.append(.run(pace: steps.last { $0.kind == .run }?.targetPace ?? 360))
                }
                Button("Add rest", systemImage: "pause.circle") { steps.append(.rest()) }
                if steps.count >= 2 {
                    Button("Repeat last 2 steps", systemImage: "repeat") {
                        steps += steps.suffix(2).map { $0.copy() }
                    }
                }
            }
        }
        .navigationTitle(plan == nil ? "New workout" : "Edit workout")
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save).disabled(steps.isEmpty)
            }
        }
        .alert("Not saved", isPresented: Binding { saveError != nil } set: { if !$0 { saveError = nil } }) {
            Button("OK") {}
        } message: {
            Text(saveError ?? "")
        }
    }

    private func duplicate(_ step: PlanStep) {
        guard let index = steps.firstIndex(where: { $0.id == step.id }) else { return }
        steps.insert(step.copy(), at: index + 1)
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let plan {
            do {
                try plan.setSteps(steps)
            } catch {
                saveError = error.localizedDescription
                return
            }
            plan.name = trimmed
        } else {
            context.insert(RunPlan(name: trimmed, steps: steps))
        }
        dismiss()
    }
}

private struct StepEditorView: View {
    @Binding var step: PlanStep

    var body: some View {
        Form {
            Picker("Type", selection: $step.kind) {
                Text("Run").tag(PlanStep.Kind.run)
                Text("Rest").tag(PlanStep.Kind.rest)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)

            switch step.kind {
            case .run:
                Section("Distance") {
                    WheelPair(value: $step.meters, majorUnit: 1000, majors: 0...42, minors: Array(stride(from: 0, to: 1000, by: 100)), labels: ("km", "m"))
                }
                Section("Target pace (per km)") {
                    Toggle("Pace target", isOn: hasPace)
                    if step.targetPace != nil {
                        WheelPair(value: pace, majorUnit: 60, majors: 2...12, minors: Array(0..<60), labels: ("min", "sec"))
                    }
                }
            case .rest:
                Section("Duration") {
                    WheelPair(value: $step.restSeconds, majorUnit: 60, majors: 0...15, minors: Array(stride(from: 0, to: 60, by: 5)), labels: ("min", "sec"))
                }
            }
        }
        .navigationTitle(step.summary)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var hasPace: Binding<Bool> {
        Binding { step.targetPace != nil } set: { step.targetPace = $0 ? 360 : nil }
    }

    private var pace: Binding<Int> {
        Binding { step.targetPace ?? 360 } set: { step.targetPace = $0 }
    }
}

/// Two side-by-side wheels editing one number, e.g. minutes + seconds or km + meters.
private struct WheelPair: View {
    @Binding var value: Int
    let majorUnit: Int
    let majors: ClosedRange<Int>
    let minors: [Int]
    let labels: (major: String, minor: String)

    var body: some View {
        HStack(spacing: 0) {
            wheel(selection: major, values: Array(majors), label: labels.major)
            wheel(selection: minor, values: minors, label: labels.minor)
        }
        .frame(height: 150)
    }

    private var major: Binding<Int> {
        Binding { value / majorUnit } set: { value = max($0 * majorUnit + value % majorUnit, 1) }
    }

    private var minor: Binding<Int> {
        // Snap to the nearest offered value so the wheel always has a valid selection.
        Binding { minors.last { $0 <= value % majorUnit } ?? 0 } set: { value = max(value / majorUnit * majorUnit + $0, 1) }
    }

    private func wheel(selection: Binding<Int>, values: [Int], label: String) -> some View {
        Picker(label, selection: selection) {
            ForEach(values, id: \.self) { Text("\($0) \(label)").tag($0) }
        }
        .pickerStyle(.wheel)
        .frame(maxWidth: .infinity)
        .clipped()
    }
}
