import Foundation

/// An action a module offers to the Assistant (`AppModule.assistantTools`).
/// This is how the Assistant reaches other modules without importing them: it only sees these.
struct ModuleTool {
    /// Claude tool definition: `name`, `description`, `input_schema`.
    let definition: JSONValue
    /// What the chat shows while it runs, e.g. "Checking your runs…".
    let label: String
    /// Gets Claude's input, returns the result Claude sees. A thrown error goes back to Claude as the result.
    let run: @MainActor (JSONValue) async throws -> JSONValue

    var name: String { definition["name"]?.string ?? "" }
}

/// A tool failure with a message meant for Claude.
struct ModuleToolError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) { errorDescription = message }
}
