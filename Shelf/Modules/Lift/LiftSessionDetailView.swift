import SwiftUI

/// A finished session: every exercise with its sets.
struct LiftSessionDetailView: View {
    let session: LiftSession

    var body: some View {
        List {
            Section {
                LabeledContent("Workout", value: session.workoutName)
                if let end = session.endDate {
                    LabeledContent("Duration", value: LiftFormat.duration(from: session.date, to: end))
                }
                LabeledContent("Sets", value: "\(session.setCount)")
                LabeledContent("Volume", value: LiftFormat.volume(session.volume))
            }

            ForEach(session.exercises) { exercise in
                Section(exercise.name) {
                    ForEach(Array(exercise.sets.enumerated()), id: \.offset) { index, set in
                        HStack {
                            Text("\(index + 1)").foregroundStyle(.secondary).frame(width: 24, alignment: .leading)
                            Text(LiftFormat.set(set)).monospacedDigit()
                        }
                    }
                }
            }
        }
        .navigationTitle(session.date.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
    }
}
