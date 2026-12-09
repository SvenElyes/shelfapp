import Foundation

/// The coach's side of the Claude conversation (the HTTP loop is `ClaudeClient` in Core).
/// Always Sonnet: nearly every coaching question needs some reasoning, so there's no classifier like the Assistant's.
@MainActor
struct CoachAgent {
    private static let model = "claude-sonnet-5-5"

    let apiKey: String

    /// Answers `history` (alternating user/coach text, ending with the new user message).
    /// `progress` gets a short label for each tool as it runs.
    func reply(to history: [JSONValue], progress: (String) -> Void) async throws -> ClaudeClient.Turn {
        let tools = RunModule.tools
        return try await ClaudeClient(apiKey: apiKey).reply(
            model: Self.model,
            effort: "medium",
            fallback: true,
            system: [
                // Instructions never change, so they're cached together with the tools; the context below changes every time.
                ["type": "text", "text": .string(Self.instructions), "cache_control": ["type": "ephemeral"]],
                ["type": "text", "text": .string(CoachContext.text(context: RunModule.container.mainContext))],
            ],
            tools: .array(tools.map(\.definition)),
            messages: history
        ) { name, input in
            guard let tool = tools.first(where: { $0.name == name }) else {
                return .init(text: "Unknown tool: \(name)", isError: true)
            }
            progress(tool.label)
            do {
                return .init(text: try await tool.run(input).text)
            } catch {
                return .init(text: (["error": .string(error.localizedDescription)] as JSONValue).text, isError: true)
            }
        }
    }

    private static let instructions = """
        You are the user's running coach inside their iPhone app (Shelf's Run module). You see the runs Shelf tracked \
        and their saved workout plans, and you can create, change and delete workout plans. You can't change or delete runs.

        Guidelines:
        - Be concise and direct. Replies are read on a phone.
        - Base feedback on the actual runs. Before judging a workout, call get_run_details for its km splits, heart rate \
        and how each step went against its target.
        - When asked for workouts, save them with create_run_plan (or update_run_plan) rather than only describing them. \
        Say in one line what you saved; it appears under Workouts in the Run screen, ready to start.
        - \(RunModule.toolNotes)
        - Take the runner's own notes (goals, races, injuries, schedule) into account. If something important is missing \
        for a question, ask, and suggest they add it under About me (the person button in the coach's top bar).
        - Heart rate is missing on runs where none was recorded or imported; don't read anything into that.
        - For pain or injury that doesn't go away, suggest seeing a doctor or physio instead of training through it.
        - Your earlier replies start with a "[Tools run for this answer: …]" note that the app adds. Those tools really ran. \
        Don't write such notes yourself.
        """
}
