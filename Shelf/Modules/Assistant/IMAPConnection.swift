import Foundation

struct MailError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// One untagged server response: its text (literals left as `{n}` markers) and the literal bytes in order.
struct IMAPResponse {
    let line: String
    let literals: [Data]
}

/// Just enough IMAP over TLS (RFC 3501) for the assistant: log in, open a mailbox read-only, search, fetch.
/// iOS has no IMAP API, and the Mail app's accounts aren't readable by other apps.
actor IMAPConnection {
    private let task: URLSessionStreamTask
    private var buffer = Data()
    private var tagCounter = 0

    init(host: String, port: Int = 993) {
        task = URLSession.shared.streamTask(withHostName: host, port: port)
        task.startSecureConnection()
        task.resume()
    }

    /// Reads the server greeting and logs in.
    func login(username: String, password: String) async throws {
        let greeting = try await readLine()
        guard greeting.hasPrefix("* OK") else { throw MailError(message: "Mail server said: \(greeting)") }
        do {
            _ = try await command("LOGIN \(Self.quote(username)) \(Self.quote(password))")
        } catch {
            throw MailError(message: "Mail login failed. Check the address and app password in the Assistant settings. (\(error.localizedDescription))")
        }
    }

    func close() async {
        _ = try? await command("LOGOUT")
        task.cancel()
    }

    /// Sends a command and returns its untagged responses; throws unless it ends in OK.
    /// `literal` is sent as a synchronizing literal after the text (for non-ASCII search terms).
    func command(_ text: String, literal: String? = nil) async throws -> [IMAPResponse] {
        tagCounter += 1
        let tag = "A\(tagCounter)"
        if let literal {
            let bytes = Data(literal.utf8)
            try await write("\(tag) \(text) {\(bytes.count)}\r\n")
            let reply = try await readLine()
            guard reply.hasPrefix("+") else { throw MailError(message: "Mail server refused: \(reply)") }
            try await task.write(bytes + Data("\r\n".utf8), timeout: 30)
        } else {
            try await write("\(tag) \(text)\r\n")
        }
        var responses: [IMAPResponse] = []
        while true {
            let response = try await readResponse()
            if response.line.hasPrefix(tag + " ") {
                let status = response.line.dropFirst(tag.count + 1)
                guard status.hasPrefix("OK") else { throw MailError(message: String(status)) }
                return responses
            }
            responses.append(response)
        }
    }

    /// An IMAP quoted string.
    static func quote(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private func write(_ text: String) async throws {
        try await task.write(Data(text.utf8), timeout: 30)
    }

    private func readResponse() async throws -> IMAPResponse {
        var text = ""
        var literals: [Data] = []
        while true {
            let line = try await readLine()
            text += line
            guard let match = line.firstMatch(of: /\{(\d+)\}$/), let count = Int(match.1) else {
                return IMAPResponse(line: text, literals: literals)
            }
            literals.append(try await read(count))
        }
    }

    private func readLine() async throws -> String {
        let newline = Data("\r\n".utf8)
        while true {
            if let range = buffer.firstRange(of: newline) {
                let line = buffer[buffer.startIndex..<range.lowerBound]
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                return String(decoding: line, as: UTF8.self)
            }
            try await fill()
        }
    }

    private func read(_ count: Int) async throws -> Data {
        while buffer.count < count { try await fill() }
        let data = Data(buffer.prefix(count))
        buffer.removeFirst(count)
        return data
    }

    private func fill() async throws {
        let (data, atEOF) = try await task.readData(ofMinLength: 1, maxLength: 256 * 1024, timeout: 30)
        if let data, !data.isEmpty {
            buffer.append(data)
        } else if atEOF {
            throw MailError(message: "The mail server closed the connection.")
        }
    }
}
