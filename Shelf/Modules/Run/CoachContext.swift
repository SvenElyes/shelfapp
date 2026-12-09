import Foundation
import SwiftData

/// What the coach knows before it calls a tool, built fresh for every request.
/// Each section is a heading and its lines; add new kinds of context as new sections here.
@MainActor
enum CoachContext {
    /// Runs listed in every request; older ones are a `get_runs` call away.
    private static let recentRunCount = 10

    static func text(context: ModelContext) -> String {
        sections(context: context)
            .map { "\($0.title):\n" + $0.lines.joined(separator: "\n") }
            .joined(separator: "\n\n")
    }

    private static func sections(context: ModelContext) -> [(title: String, lines: [String])] {
        let now = Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute())
        let profile = UserDefaults.standard.string(forKey: CoachProfileView.key)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return [
            ("About the runner, written by them", profile.isEmpty ? ["(nothing yet)"] : [profile]),
            ("Now", ["\(now) (\(TimeZone.current.identifier))"]),
            ("Recent runs, newest first (id is for get_run_details)", recentRuns(context)),
            ("Saved workout plans", plans(context)),
        ]
    }

    private static func recentRuns(_ context: ModelContext) -> [String] {
        var descriptor = FetchDescriptor<RunRecord>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = recentRunCount
        let runs = (try? context.fetch(descriptor)) ?? []
        guard !runs.isEmpty else { return ["(no runs yet)"] }
        return runs.map { run in
            [
                run.date.formatted(.dateTime.weekday().day().month().hour().minute()),
                RunFormat.distance(run.distance),
                RunFormat.duration(run.duration),
                "\(RunFormat.pace(run.pace)) /km",
                run.avgHeartRate.map { "\(Int($0)) bpm avg" },
                run.planName.map { "plan \"\($0)\"" },
                "id \(Int(run.date.timeIntervalSince1970))",
            ].compactMap(\.self).joined(separator: " · ")
        }.map { "- " + $0 }
    }

    private static func plans(_ context: ModelContext) -> [String] {
        let plans = (try? context.fetch(FetchDescriptor<RunPlan>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        guard !plans.isEmpty else { return ["(none)"] }
        return plans.map { "- \($0.name.isEmpty ? "Untitled" : $0.name): \($0.summary)" }
    }
}
