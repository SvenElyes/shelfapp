import Foundation

/// A parsed email: decoded headers, the readable text, and attachment names.
/// Handles what real mail needs: multipart, base64 / quoted-printable, charsets, encoded-word headers, HTML-only bodies.
struct MailMessage: Sendable {
    var headers: [String: String] = [:]
    var text = ""
    var attachments: [String] = []
    /// Set by `MailClient`.
    var id = ""
    var threadID: String?
    var unread = false

    /// For lists: who, what, when, and the start of the text.
    var summary: JSONValue {
        [
            "id": .string(id),
            "thread_id": JSONValue(threadID),
            "from": JSONValue(headers["from"]),
            "subject": JSONValue(headers["subject"]),
            "date": JSONValue(headers["date"]),
            "unread": .bool(unread),
            "snippet": .string(String(text.replacing(/\s+/, with: " ").prefix(300))),
        ]
    }

    var full: JSONValue {
        [
            "id": .string(id),
            "thread_id": JSONValue(threadID),
            "from": JSONValue(headers["from"]),
            "to": JSONValue(headers["to"]),
            "cc": JSONValue(headers["cc"]),
            "date": JSONValue(headers["date"]),
            "subject": JSONValue(headers["subject"]),
            "text": .string(String(text.prefix(20_000))),
            "attachments": .array(attachments.map(JSONValue.string)),
        ]
    }

    static func parse(_ data: Data) -> MailMessage {
        // Latin-1 maps every byte to one character and back, so the raw bytes survive until each part is decoded.
        // Line endings normalized to \n up front, so nothing below has to care about \r\n.
        let raw = (String(data: data, encoding: .isoLatin1) ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        let (headers, body) = MIME.split(raw)
        var message = MailMessage()
        message.headers = headers.mapValues(MIME.decodeHeader)
        var plain: [String] = []
        var html: [String] = []
        MIME.walk(headers: headers, body: body, plain: &plain, html: &html, attachments: &message.attachments)
        message.text = (plain.isEmpty ? html.map(MIME.htmlToText) : plain)
            .joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return message
    }
}

enum MIME {
    /// Raw (Latin-1, \n line endings) text → lowercased header names with unfolded values, and the body.
    static func split(_ raw: String) -> ([String: String], String) {
        let separator = raw.range(of: "\n\n")
        let head = separator.map { String(raw[..<$0.lowerBound]) } ?? raw
        let body = separator.map { String(raw[$0.upperBound...]) } ?? ""
        var headers: [String: String] = [:]
        for line in head.replacing(/\n[ \t]+/, with: " ").split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            if headers[name] == nil {
                headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return (headers, body)
    }

    /// Recursively collects text parts and attachment names.
    static func walk(headers: [String: String], body: String, plain: inout [String], html: inout [String], attachments: inout [String]) {
        let (type, params) = parameters(headers["content-type"] ?? "text/plain")
        if type.hasPrefix("multipart/"), let boundary = params["boundary"] {
            let chunks = body.components(separatedBy: "--" + boundary).dropFirst()
            for chunk in chunks where !chunk.hasPrefix("--") {
                let part = chunk.hasPrefix("\n") ? String(chunk.dropFirst()) : chunk
                let (partHeaders, partBody) = split(part)
                walk(headers: partHeaders, body: partBody, plain: &plain, html: &html, attachments: &attachments)
            }
            return
        }
        let disposition = headers["content-disposition"].map(parameters)
        let filename = disposition?.1["filename"] ?? params["name"]
        if disposition?.0 == "attachment" || !(type == "text/plain" || type == "text/html") {
            if !type.hasPrefix("multipart/") {
                attachments.append(filename.map(decodeHeader) ?? type)
            }
            return
        }
        let text = decodeBody(body, encoding: headers["content-transfer-encoding"], charset: params["charset"])
        if type == "text/html" { html.append(text) } else { plain.append(text) }
    }

    /// "text/plain; charset=\"utf-8\"" → ("text/plain", ["charset": "utf-8"]).
    static func parameters(_ value: String) -> (String, [String: String]) {
        let pieces = value.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        var params: [String: String] = [:]
        for piece in pieces.dropFirst() {
            guard let equals = piece.firstIndex(of: "=") else { continue }
            var name = piece[..<equals].lowercased()
            var value = piece[piece.index(after: equals)...].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            // RFC 2231: filename*=utf-8''R%C3%A9sum%C3%A9.pdf
            if name.hasSuffix("*") {
                name.removeLast()
                if let quote = value.range(of: "''") { value = String(value[quote.upperBound...]) }
                value = value.removingPercentEncoding ?? value
            }
            params[name] = value
        }
        return ((pieces.first ?? "text/plain").lowercased(), params)
    }

    static func decodeBody(_ body: String, encoding: String?, charset: String?) -> String {
        let bytes = latin1Bytes(body)
        let decoded: Data
        switch encoding?.lowercased() {
        case "base64": decoded = base64(String(decoding: bytes, as: UTF8.self))
        case "quoted-printable": decoded = quotedPrintable(bytes, underscoreIsSpace: false)
        default: decoded = bytes
        }
        return text(decoded, charset: charset)
    }

    /// Raw header value → readable text: raw UTF-8 bytes and "=?utf-8?B?…?=" encoded words.
    static func decodeHeader(_ value: String) -> String {
        let bytes = latin1Bytes(value)
        let value = String(data: bytes, encoding: .utf8) ?? value
        let joined = value.replacing(/\?=\s+=\?/, with: "?==?")
        return joined.replacing(/=\?([^?]+)\?([bBqQ])\?([^?]*)\?=/) { match in
            let data = match.2.lowercased() == "b"
                ? base64(String(match.3))
                : quotedPrintable(Data(match.3.utf8), underscoreIsSpace: true)
            return text(data, charset: String(match.1))
        }
    }

    static func htmlToText(_ html: String) -> String {
        var text = html
        for tag in ["style", "script", "head", "title"] {
            text = text.replacing(try! Regex("<\(tag)\\b.*?</\(tag)>").ignoresCase().dotMatchesNewlines(), with: "")
        }
        text = text.replacing(/<br\s*\/?>/.ignoresCase(), with: "\n")
        text = text.replacing(/<\/(p|div|tr|li|h[1-6]|table|blockquote)>/.ignoresCase(), with: "\n")
        text = text.replacing(/<li\b[^>]*>/.ignoresCase(), with: "\n• ")
        text = text.replacing(/<[^>]+>/, with: "")
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"]
        for (entity, character) in entities {
            text = text.replacingOccurrences(of: entity, with: character, options: .caseInsensitive)
        }
        text = text.replacing(/&#(\d+);/) { match in
            Int(match.1).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? ""
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\n").replacing(/\n{3,}/, with: "\n\n")
    }

    // MARK: Byte-level helpers

    private static func latin1Bytes(_ text: String) -> Data {
        Data(text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
    }

    private static func base64(_ text: String) -> Data {
        var clean = text.filter { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" || $0 == "=" }
        clean = String(clean.prefix(clean.count / 4 * 4))  // a truncated fetch can cut the last group
        return Data(base64Encoded: clean, options: .ignoreUnknownCharacters) ?? Data()
    }

    private static func quotedPrintable(_ data: Data, underscoreIsSpace: Bool) -> Data {
        let bytes = [UInt8](data)
        var output = Data()
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "=") {
                // Soft line break.
                if index + 1 < bytes.count, bytes[index + 1] == 13 || bytes[index + 1] == 10 {
                    index += bytes[index + 1] == 13 && index + 2 < bytes.count && bytes[index + 2] == 10 ? 3 : 2
                    continue
                }
                if index + 2 < bytes.count, let value = UInt8(String(decoding: bytes[index + 1...index + 2], as: UTF8.self), radix: 16) {
                    output.append(value)
                    index += 3
                    continue
                }
            }
            output.append(underscoreIsSpace && byte == UInt8(ascii: "_") ? UInt8(ascii: " ") : byte)
            index += 1
        }
        return output
    }

    private static func text(_ data: Data, charset: String?) -> String {
        let name = (charset ?? "utf-8").trimmingCharacters(in: CharacterSet(charactersIn: "\" ")).lowercased()
        if name == "utf-8" || name == "utf8" || name == "us-ascii" {
            return String(decoding: data, as: UTF8.self)
        }
        let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        if encoding != kCFStringEncodingInvalidId,
           let text = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)))
        {
            return text
        }
        return String(decoding: data, as: UTF8.self)
    }
}
