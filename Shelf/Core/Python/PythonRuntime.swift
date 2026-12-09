import Foundation

/// The embedded Python interpreter (Vendor/Python.xcframework, installed into the app by
/// tools/install_python.sh). Python code in the app bundle is importable by module name.
///
/// Calls are JSON in, JSON out, and run one at a time on a background thread:
/// they can block for a long time (network), so never call Python from the main actor directly.
enum PythonRuntime {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static let queue = DispatchQueue(label: "com.elyles.shelf.python", qos: .userInitiated)
    nonisolated(unsafe) private static var started = false  // only touched on `queue`

    /// Calls `module.function(json)` and returns the JSON string it returns.
    static func call(_ module: String, _ function: String, json: String = "{}") async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    try startIfNeeded()
                    let raw = shelf_py_call(module, function, json)!
                    defer { shelf_py_free(raw) }
                    continuation.resume(returning: String(cString: raw))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Like `call`, with Codable arguments and result. A `{"error": …}` reply becomes a thrown `Failure`.
    static func call<Result: Decodable>(_ module: String, _ function: String,
                                        _ argument: some Encodable, as: Result.Type = Result.self) async throws -> Result {
        let json = String(decoding: try JSONEncoder().encode(argument), as: UTF8.self)
        let reply = Data(try await call(module, function, json: json).utf8)
        if let error = try? JSONDecoder().decode(ErrorReply.self, from: reply) {
            throw Failure(message: error.error)
        }
        return try JSONDecoder().decode(Result.self, from: reply)
    }

    private struct ErrorReply: Decodable { let error: String }

    private static func startIfNeeded() throws {
        guard !started else { return }
        let resources = Bundle.main.bundlePath
        let home = resources + "/python"
        guard FileManager.default.fileExists(atPath: home) else {
            throw Failure(message: "Python isn't bundled in this build (run tools/fetch_python.sh, then rebuild).")
        }
        if let error = shelf_py_start(home, resources) {
            defer { shelf_py_free(error) }
            throw Failure(message: "Python failed to start: \(String(cString: error))")
        }
        started = true
    }
}
