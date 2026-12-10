import Foundation
import SwiftData

/// What Claude can do with runs and workouts, both in the Assistant and in the coach (`CoachAgent`). It can read runs,
/// and create, change and delete workout plans, but never delete or change a run (those can't be recovered).
extension RunModule {
    var assistantInstructions: String? {
        """
        Runs (Shelf's Run module tracks the user's runs and workout plans):
        - Warden: before asking about a running event (run, jog, intervals, Laufen …), call get_runs for today. If a run is logged \
        around that time, confirm it with warden_confirm without asking, and mention it in the warden line (e.g. "Run ✓ 5.2 km").
        - \(Self.toolNotes)
        """
    }

    var assistantTools: [ModuleTool] { Self.tools }

    /// How to read and write paces and plans; part of both the Assistant's and the coach's instructions.
    static let toolNotes = """
        Paces are minutes:seconds per km ("5:30"). A workout plan is a list of run steps (distance, optional pace) and rest steps; \
        write repeats out step by step (6 × 800 m with rests = 11 steps, no rest after the last).
        """

    static var tools: [ModuleTool] {
        [
            ModuleTool(definition: [
                "name": "get_runs",
                "description": "Runs tracked in Shelf, oldest first: id, start/end time, distance, active time, pace, heart rate, workout plan followed.",
                "input_schema": ["type": "object", "properties": [
                    "start": ["type": "string", "description": "Start date YYYY-MM-DD. Defaults to 30 days ago."],
                    "end": ["type": "string", "description": "End date YYYY-MM-DD (inclusive). Defaults to today."],
                ]],
            ], label: "Checking your runs…") { input in
                let calendar = Calendar.current
                let today = calendar.startOfDay(for: .now)
                let start = Self.day(input["start"]?.string) ?? calendar.date(byAdding: .day, value: -30, to: today)!
                let end = calendar.date(byAdding: .day, value: 1, to: Self.day(input["end"]?.string) ?? today)!
                let runs = try Self.context.fetch(FetchDescriptor<RunRecord>(
                    predicate: #Predicate { $0.date >= start && $0.date < end }, sortBy: [SortDescriptor(\.date)]
                ))
                return .array(runs.map(Self.json))
            },

            ModuleTool(definition: [
                "name": "get_run_details",
                "description": "One run in detail: its km splits, and for a workout each step's result against its target.",
                "input_schema": ["type": "object", "properties": [
                    "id": ["type": "string", "description": "Run id from get_runs."],
                ], "required": ["id"]],
            ], label: "Checking your run…") { input in
                let run = try Self.run(id: input["id"]?.string)
                var result = Self.json(run)
                guard run.isReadable else {
                    throw ModuleToolError("This run's splits and steps can't be read. Only its totals (from get_runs) are available.")
                }
                let details = run.details
                if case .object(var fields) = result {
                    fields["km_splits"] = .array(details.splits.enumerated().map { index, split in
                        ["km": .number(Double(index + 1)), "time": .string(RunFormat.duration(split.seconds)),
                         "avg_heart_rate": Self.number(split.avgHeartRate)]
                    })
                    fields["steps"] = .array(details.steps.map { step in
                        [
                            "step": .string(step.step.summary),
                            "completed": .bool(step.completed),
                            "distance_m": .number(step.meters.rounded()),
                            "time": .string(RunFormat.duration(step.seconds)),
                            "pace": step.step.kind == .run ? .string(RunFormat.pace(step.pace)) : .null,
                            "avg_heart_rate": Self.number(step.avgHeartRate),
                        ]
                    })
                    result = .object(fields)
                }
                return result
            },

            ModuleTool(definition: [
                "name": "get_run_plans",
                "description": "Saved workout plans with their steps.",
                "input_schema": ["type": "object", "properties": [:]],
            ], label: "Checking your workouts…") { _ in
                let plans = try Self.context.fetch(FetchDescriptor<RunPlan>(sortBy: [SortDescriptor(\.createdAt)]))
                return .array(plans.map { plan in
                    guard plan.isReadable else {
                        return ["name": .string(plan.name), "error": "Its saved steps can't be read. It can be deleted, not changed."]
                    }
                    return ["name": .string(plan.name), "summary": .string(plan.summary), "steps": .array(plan.steps.map { .string($0.summary) })]
                })
            },

            ModuleTool(definition: [
                "name": "create_run_plan",
                "description": "Save a new workout plan. It shows up in the Run module, ready to start.",
                "input_schema": ["type": "object", "properties": [
                    "name": ["type": "string", "description": "Plan name, e.g. '6 × 800 m @ 5:30'."],
                    "steps": Self.stepsSchema,
                ], "required": ["name", "steps"]],
            ], label: "Saving the workout…") { input in
                let name = input["name"]?.string ?? ""
                guard try Self.plans(named: name).isEmpty else { throw ModuleToolError("A plan named \(name) already exists.") }
                let plan = RunPlan(name: name, steps: try Self.steps(input["steps"]))
                Self.context.insert(plan)
                try Self.context.save()
                return ["status": "created", "summary": .string(plan.summary)]
            },

            ModuleTool(definition: [
                "name": "update_run_plan",
                "description": "Rename a workout plan or replace its steps. Steps are replaced as a whole, so send the full new list.",
                "input_schema": ["type": "object", "properties": [
                    "name": ["type": "string", "description": "Current plan name."],
                    "new_name": ["type": "string", "description": "New name."],
                    "steps": Self.stepsSchema,
                ], "required": ["name"]],
            ], label: "Saving the workout…") { input in
                let plan = try Self.plan(named: input["name"]?.string)
                if input["steps"] != nil { try plan.setSteps(Self.steps(input["steps"])) }
                if let newName = input["new_name"]?.string { plan.name = newName }
                try Self.context.save()
                return ["status": "updated", "name": .string(plan.name), "summary": .string(plan.summary)]
            },

            ModuleTool(definition: [
                "name": "delete_run_plan",
                "description": "Delete a workout plan. Runs done with it are kept.",
                "input_schema": ["type": "object", "properties": [
                    "name": ["type": "string", "description": "Plan name."],
                ], "required": ["name"]],
            ], label: "Deleting the workout…") { input in
                let plan = try Self.plan(named: input["name"]?.string)
                Self.context.delete(plan)
                try Self.context.save()
                return ["status": "deleted"]
            },
        ]
    }

    private static let stepsSchema: JSONValue = [
        "type": "array",
        "description": "Steps in order.",
        "items": ["type": "object", "properties": [
            "type": ["type": "string", "enum": ["run", "rest"]],
            "meters": ["type": "integer", "description": "Run steps: distance in meters."],
            "pace": ["type": "string", "description": "Run steps: target pace per km as m:ss, e.g. '5:30'. Leave out for no target."],
            "rest_seconds": ["type": "integer", "description": "Rest steps: length in seconds."],
        ], "required": ["type"]],
    ]

    private static var context: ModelContext { container.mainContext }

    private static func json(_ run: RunRecord) -> JSONValue {
        let iso = Date.ISO8601FormatStyle(timeZone: .current)
        return [
            "id": .string(String(Int(run.date.timeIntervalSince1970))),
            "start": .string(run.date.formatted(iso)),
            "end": .string(run.timeRange.upperBound.formatted(iso)),
            "distance_km": .number((run.distance / 10).rounded() / 100),
            "active_time": .string(RunFormat.duration(run.duration)),
            "pace": .string(RunFormat.pace(run.pace)),
            "target_pace": run.targetPace.map { .string(RunFormat.pace(Double($0))) } ?? .null,
            "avg_heart_rate": number(run.avgHeartRate),
            "max_heart_rate": number(run.maxHeartRate),
            "plan": JSONValue(run.planName),
        ]
    }

    private static func number(_ value: Double?) -> JSONValue {
        value.map { .number($0.rounded()) } ?? .null
    }

    /// "2026-10-27" → local midnight.
    private static func day(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: String(text.prefix(10)))
    }

    /// Run ids are the start time in whole seconds since 1970.
    private static func run(id: String?) throws -> RunRecord {
        guard let seconds = id.flatMap(Double.init) else { throw ModuleToolError("Unknown run id. Get ids from get_runs.") }
        let start = Date(timeIntervalSince1970: seconds), end = start.addingTimeInterval(1)
        let runs = try context.fetch(FetchDescriptor<RunRecord>(predicate: #Predicate { $0.date >= start && $0.date < end }))
        guard let run = runs.first else { throw ModuleToolError("No run with id \(seconds). Get ids from get_runs.") }
        return run
    }

    private static func plans(named name: String) throws -> [RunPlan] {
        try context.fetch(FetchDescriptor<RunPlan>()).filter { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    /// Exact name (any case), else the one plan whose name contains it.
    private static func plan(named name: String?) throws -> RunPlan {
        let name = name ?? ""
        if let plan = try plans(named: name).first { return plan }
        let matches = try context.fetch(FetchDescriptor<RunPlan>()).filter { $0.name.localizedCaseInsensitiveContains(name) }
        guard matches.count == 1 else {
            throw ModuleToolError(matches.isEmpty
                ? "No plan named \(name). Check get_run_plans."
                : "Several plans match \(name): \(matches.map(\.name).joined(separator: ", ")).")
        }
        return matches[0]
    }

    static func steps(_ value: JSONValue?) throws -> [PlanStep] {
        let items = value?.array ?? []
        guard !items.isEmpty else { throw ModuleToolError("A plan needs at least one step.") }
        return try items.map { item in
            switch item["type"]?.string {
            case "run":
                guard let meters = item["meters"]?.int, meters > 0 else { throw ModuleToolError("Run steps need meters.") }
                return .run(meters: meters, pace: try pace(item["pace"]?.string))
            case "rest":
                guard let seconds = item["rest_seconds"]?.int, seconds > 0 else { throw ModuleToolError("Rest steps need rest_seconds.") }
                return .rest(seconds: seconds)
            default:
                throw ModuleToolError("Step type must be run or rest.")
            }
        }
    }

    /// "5:30" → 330 seconds per km; nil or empty → no target.
    static func pace(_ text: String?) throws -> Int? {
        guard let text, !text.isEmpty else { return nil }
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0..<60).contains(parts[1]), (2...20).contains(parts[0]) else {
            throw ModuleToolError("Pace must look like 5:30 (minutes:seconds per km).")
        }
        return parts[0] * 60 + parts[1]
    }
}
