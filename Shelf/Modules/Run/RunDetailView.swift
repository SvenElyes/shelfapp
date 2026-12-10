import MapKit
import SwiftUI

/// Summary of a finished run: route, totals, km splits, and how each workout step went.
struct RunDetailView: View {
    let run: RunRecord

    @Environment(\.openURL) private var openURL
    @State private var recalculateError: String?

    var body: some View {
        let details = run.details
        List {
            if !run.isReadable {
                Section {
                    Label("This run's splits, steps and route couldn't be read. They're kept as saved, but can't be shown or changed.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }

            if details.route.count > 1 {
                Map(interactionModes: []) {
                    MapPolyline(coordinates: details.route.map(\.coordinate))
                        .stroke(.orange, lineWidth: 4)
                }
                .frame(height: 220)
                .listRowInsets(EdgeInsets())
            }

            Section {
                LabeledContent("Distance", value: RunFormat.distance(run.distance))
                LabeledContent("Time", value: RunFormat.duration(run.duration))
                LabeledContent("Avg pace", value: "\(RunFormat.pace(run.pace)) /km")
                if let target = run.targetPace {
                    LabeledContent("Target pace", value: "\(RunFormat.pace(Double(target))) /km")
                }
                if let avg = run.avgHeartRate {
                    LabeledContent("Avg heart rate", value: "\(Int(avg)) bpm")
                }
                if let max = run.maxHeartRate {
                    LabeledContent("Max heart rate", value: "\(Int(max)) bpm")
                }
            }

            if run.avgHeartRate == nil {
                Section {
                    Button("Import heart rate", systemImage: "heart") { openURL(HeartRateImport.shortcutURL) }
                } footer: {
                    Text(HeartRateImport.shared.message
                         ?? "Runs the “Shelf Heart Rate” shortcut, which reads the heart rate a Fitness app workout recorded during this run.")
                }
            }

            if !details.steps.isEmpty {
                Section(run.planName ?? "Workout") {
                    ForEach(Array(details.steps.enumerated()), id: \.offset) { _, result in
                        StepResultRow(result: result)
                    }
                }
            }

            if RunDebugLog.shareFile(for: run.date) != nil {
                Section {
                    Button("Recalculate distance", systemImage: "arrow.clockwise") {
                        do {
                            try run.recalculateDistance()
                        } catch {
                            recalculateError = error.localizedDescription
                        }
                    }
                } footer: {
                    Text(recalculateError ?? "Measures distance and km splits again from this run's GPS data, with the app's latest logic.")
                }
            }

            if !details.splits.isEmpty {
                Section("Splits") {
                    ForEach(Array(details.splits.enumerated()), id: \.offset) { index, split in
                        HStack {
                            Text("Km \(index + 1)")
                            Spacer()
                            if let hr = split.avgHeartRate {
                                Text("\(Int(hr)) ♥︎").foregroundStyle(.secondary)
                            }
                            Text(RunFormat.pace(split.seconds)).monospacedDigit().frame(width: 60, alignment: .trailing)
                        }
                    }
                }
            }
        }
        .navigationTitle(run.date.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // One CSV row per second of the run; only runs recorded since logging was added have one.
            if let file = RunDebugLog.shareFile(for: run.date) {
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: file)
                }
            }
        }
    }
}

private struct StepResultRow: View {
    let result: StepResult

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(result.step.summary)
                Text([
                    result.step.kind == .run ? RunFormat.distance(result.meters) : nil,
                    RunFormat.duration(result.seconds),
                    result.avgHeartRate.map { "\(Int($0)) ♥︎" },
                    result.completed ? nil : "not finished",
                ].compactMap(\.self).joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if result.step.kind == .run {
                VStack(alignment: .trailing) {
                    Text(RunFormat.pace(result.pace)).monospacedDigit()
                    if let delta {
                        Text(delta.text).font(.caption.bold()).foregroundStyle(delta.color)
                    }
                }
            }
        }
    }

    /// Actual pace minus target, e.g. "−4 s" (faster) or "+12 s" (slower).
    private var delta: (text: String, color: Color)? {
        guard let target = result.step.targetPace, let pace = result.pace else { return nil }
        let diff = Int((pace - Double(target)).rounded())
        let color: Color = abs(Double(diff)) <= RunSession.paceTolerance ? .green : .orange
        return (diff > 0 ? "+\(diff) s" : diff < 0 ? "−\(-diff) s" : "on target", color)
    }
}
