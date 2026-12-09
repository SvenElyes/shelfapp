import SwiftData
import SwiftUI

/// Full-screen view while running; shows the summary once the run is saved.
struct LiveRunView: View {
    /// UserDefaults key for showing `DebugPanel` while running.
    static let debugKey = "run.debug"

    let session: RunSession

    @AppStorage(debugKey) private var debug = false
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingEnd = false
    @State private var summary: RunRecord?

    var body: some View {
        NavigationStack {
            if let summary {
                RunDetailView(run: summary)
                    .toolbar {
                        Button("Done") { dismiss() }
                    }
            } else {
                live
            }
        }
        .task { await session.start() }
    }

    private var live: some View {
        VStack(spacing: 24) {
            StepHeader(session: session)
            Spacer(minLength: 0)
            mainReadout
            HStack {
                stat("Distance", RunFormat.distance(session.distance))
                stat("Time", RunFormat.duration(session.elapsed))
                if HeartRateMonitor.isEnabled {
                    stat("Heart rate", session.heartRate.map { "\(Int($0)) ♥︎" } ?? "--")
                }
            }
            if debug {
                DebugPanel(session: session)
            }
            Spacer(minLength: 0)
            controls
        }
        .padding()
        .confirmationDialog("End run?", isPresented: $confirmingEnd, titleVisibility: .visible) {
            Button("Save run") { Task { await end(save: true) } }
            Button("Discard run", role: .destructive) { Task { await end(save: false) } }
        }
    }

    @ViewBuilder
    private var mainReadout: some View {
        VStack(spacing: 4) {
            if let remaining = session.restRemaining {
                Text("REST").font(.headline).foregroundStyle(.secondary)
                big(RunFormat.duration(remaining.rounded(.up)))
            } else {
                Text("PACE /KM").font(.headline).foregroundStyle(.secondary)
                big(RunFormat.pace(session.pace))
                    .foregroundStyle(paceColor)
                if let target = session.targetPace {
                    Text("Target \(RunFormat.pace(Double(target)))\(statusText)")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(paceColor)
                }
            }
        }
        .animation(.default, value: session.paceStatus)
    }

    private var paceColor: Color {
        switch session.paceStatus {
        case .onPace: .green
        case .tooSlow, .tooFast: .orange
        case nil: .primary
        }
    }

    private var statusText: String {
        switch session.paceStatus {
        case .tooSlow: " · speed up"
        case .tooFast: " · slow down"
        case .onPace, nil: ""
        }
    }

    private var controls: some View {
        HStack(spacing: 40) {
            control("forward.end.fill", "Skip step") { session.skipStep() }
                .disabled(session.currentStep == nil || session.state != .running)

            Group {
                if session.state == .paused {
                    control("play.fill", "Resume", size: 88) { session.resume() }
                } else {
                    control("pause.fill", "Pause", size: 88) { session.pause() }
                        .disabled(session.state != .running)
                }
            }

            control("stop.fill", "End") { confirmingEnd = true }
                .tint(.red)
        }
    }

    private func end(save: Bool) async {
        await session.end()
        guard save else { return dismiss() }
        let record = session.makeRecord()
        context.insert(record)
        summary = record
    }

    private func big(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 96, weight: .bold, design: .rounded))
            .monospacedDigit()
            .minimumScaleFactor(0.5)
            .lineLimit(1)
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func control(_ icon: String, _ label: String, size: CGFloat = 60, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.4))
                .frame(width: size, height: size)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.circle)
        .accessibilityLabel(label)
    }
}

/// The raw numbers behind the pace readout, for checking the logic on a real run.
private struct DebugPanel: View {
    let session: RunSession

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let gps = session.lastGPS {
                Text("GPS ±\(Int(gps.accuracy)) m · \(gps.verdict) · \(Int(session.elapsed - gps.time)) s ago")
                Text("Speed \(f(gps.speed)) ±\(f(gps.speedAccuracy)) m/s")
            } else {
                Text("No GPS yet")
            }
            Text("Window speed \(session.windowSpeed.map(f) ?? "--") m/s → \(RunFormat.pace(session.windowSpeed.map { 1000 / $0 }))")
            Text("Position pace \(RunFormat.pace(session.positionPace))")
            Text("Using: \(session.paceSource?.rawValue ?? "none") · distance \(Int(session.distance)) m")
            if let event = session.lastEvent {
                Text(event).lineLimit(2)
            }
        }
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func f(_ value: Double) -> String { String(format: "%.2f", value) }
}

private struct StepHeader: View {
    let session: RunSession

    var body: some View {
        VStack(spacing: 8) {
            if session.steps.isEmpty {
                Text(session.freeTargetPace.map { "Free run · target \(RunFormat.pace(Double($0))) /km" } ?? "Free run")
                    .font(.headline)
            } else if session.isPlanComplete {
                Text("Workout complete").font(.headline)
                Text("Keep going or end the run").foregroundStyle(.secondary)
            } else if let step = session.currentStep {
                Text("Step \(session.stepIndex + 1) of \(session.steps.count)")
                    .font(.subheadline).foregroundStyle(.secondary)
                Text(step.kind == .run ? step.summary : "Rest")
                    .font(.title2.bold())
                if let progress = session.stepProgress {
                    ProgressView(value: progress)
                    if step.kind == .run {
                        Text("\(Int(max(0, Double(step.meters) - session.stepDistance))) m to go")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Text(session.nextStep.map { "Next: \($0.summary)" } ?? "Last step")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if session.state == .ready {
                Text("Getting ready…").foregroundStyle(.secondary)
            }
        }
    }
}
