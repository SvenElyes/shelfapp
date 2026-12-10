import SwiftData
import SwiftUI

/// Live run tracking with GPS pace, AirPods heart rate, and voice-coached pace workouts.
struct RunModule: AppModule {
    let id = "run"
    let name = "Run"
    let icon = "figure.run"
    let tint = Color.orange

    var rootView: AnyView { AnyView(RunHomeView().modelContainer(Self.container)) }

    func handle(_ url: URL) -> Bool {
        guard url.host() == id, url.path() == "/heartrate" else { return false }
        HeartRateImport.shared.handle(url, context: Self.container.mainContext)
        return true
    }

    /// Own named store, so other modules' SwiftData models never share a file with these.
    static let container: ModelContainer = {
        do {
            return try ModelContainer(for: RunPlan.self, RunRecord.self, configurations: ModelConfiguration("Run"))
        } catch {
            fatalError("Run store failed to open: \(error)")
        }
    }()
}

struct RunHomeView: View {
    @Query(sort: \RunPlan.createdAt) private var plans: [RunPlan]
    @Query(sort: \RunRecord.date, order: .reverse) private var runs: [RunRecord]
    @Environment(\.modelContext) private var context
    @AppStorage("run.freePace") private var freePace = 360
    @AppStorage("run.freePaceOn") private var freePaceOn = true
    @State private var activeRun: RunSession?
    @State private var editingPlan: RunPlan?
    @State private var showingCoach = false
    @AppStorage(VoiceCoach.voiceKey) private var voiceID = ""
    @AppStorage(LiveRunView.debugKey) private var debug = false

    /// Reads `voiceID` so the row refreshes when a new voice is picked.
    private var voiceName: String {
        _ = voiceID
        return VoiceCoach.chosenVoice?.name ?? "Default"
    }

    var body: some View {
        List {
            Section {
                Toggle("Target pace", isOn: $freePaceOn)
                if freePaceOn {
                    Stepper(value: $freePace, in: 180...720, step: 5) {
                        LabeledContent("Pace", value: "\(RunFormat.pace(Double(freePace))) /km")
                    }
                }
                Button {
                    activeRun = RunSession(targetPace: freePaceOn ? freePace : nil)
                } label: {
                    Label("Start run", systemImage: "play.fill")
                }
            } header: {
                Text("Free run")
            } footer: {
                if !HeartRateMonitor.isEnabled {
                    Text("For heart rate, also start an Outdoor Run in the Fitness app, then tap Import heart rate on the run's summary.")
                }
            }

            Section("Workouts") {
                // Two separate buttons per row (edit, start); a NavigationLink row would swallow the Start tap.
                ForEach(plans) { plan in
                    HStack {
                        Button {
                            editingPlan = plan
                        } label: {
                            VStack(alignment: .leading) {
                                Text(plan.name.isEmpty ? "Untitled" : plan.name)
                                if plan.isReadable {
                                    Text(plan.summary).font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text("Couldn't read its steps. Swipe to delete.").font(.caption).foregroundStyle(.red)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .disabled(!plan.isReadable)

                        Button("Start", systemImage: "play.fill") {
                            activeRun = RunSession(plan: plan)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .disabled(plan.steps.isEmpty)
                    }
                }
                .onDelete { $0.map { plans[$0] }.forEach(context.delete) }

                NavigationLink {
                    // Pushed screens don't inherit this view's model context, so hand it over explicitly.
                    PlanEditorView(plan: nil).modelContext(context)
                } label: {
                    Label("New workout", systemImage: "plus")
                }
            }

            Section {
                Button {
                    showingCoach = true
                } label: {
                    Label("Coach", systemImage: "bubble.left.and.text.bubble.right")
                }
            }

            Section("Voice coach") {
                NavigationLink {
                    VoicePickerView()
                } label: {
                    LabeledContent("Voice", value: voiceName)
                }
            }

            Section {
                Toggle("Show debug info while running", isOn: $debug)
            } header: {
                Text("Developer")
            } footer: {
                Text("Every run also saves its raw GPS, pace and voice data. Share it as a CSV with the ↑ button on the run's summary.")
            }

            Section("History") {
                if runs.isEmpty {
                    Text("No runs yet").foregroundStyle(.secondary)
                }
                ForEach(runs) { run in
                    NavigationLink {
                        RunDetailView(run: run).modelContext(context)
                    } label: {
                        RunRow(run: run)
                    }
                }
                .onDelete { $0.map { runs[$0] }.forEach(context.delete) }
            }
        }
        .navigationDestination(item: $editingPlan) { PlanEditorView(plan: $0).modelContext(context) }
        .fullScreenCover(item: $activeRun) { LiveRunView(session: $0).modelContext(context) }
        .sheet(isPresented: $showingCoach) { CoachView() }
    }
}

private struct RunRow: View {
    let run: RunRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(run.date, format: .dateTime.weekday().day().month().hour().minute())
                Spacer()
                Text(RunFormat.distance(run.distance)).bold()
            }
            Text([
                run.planName,
                RunFormat.duration(run.duration),
                "\(RunFormat.pace(run.pace)) /km",
            ].compactMap(\.self).joined(separator: " · "))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
