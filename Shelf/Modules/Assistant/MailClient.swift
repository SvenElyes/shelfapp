import Foundation
import MessageUI
import SwiftUI

/// "gmail:1234:INBOX": account, IMAP UID, mailbox (UIDs are only unique within a mailbox).
struct MailID {
    let account: String
    let uid: Int
    let mailbox: String

    init(account: String, uid: Int, mailbox: String) {
        self.account = account
        self.uid = uid
        self.mailbox = mailbox
    }

    init(_ text: String) throws {
        let parts = text.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3, let uid = Int(parts[1]) else { throw MailError(message: "Not an email id: \(text)") }
        self.init(account: parts[0], uid: uid, mailbox: parts[2])
    }

    var string: String { "\(account):\(uid):\(mailbox)" }
}

/// Reads one mailbox over IMAP (Gmail with an app password, or TU Berlin). Read-only: mailboxes are opened
/// with EXAMINE and bodies fetched with BODY.PEEK, so nothing gets marked as read.
struct MailClient: Sendable {
    let account: String
    let host: String
    let username: String
    let password: String
    let isGmail: Bool

    func unread(max: Int) async throws -> [MailMessage] {
        try await session { connection in
            _ = try await connection.command("EXAMINE INBOX")
            let uids = try await search(connection, "UNSEEN")
            return try await fetch(connection, mailbox: "INBOX", uids: uids.suffix(max), limit: 30_000).reversed()
        }
    }

    /// Gmail: Gmail search syntax over All Mail. Others: text search in the inbox.
    func search(_ query: String, max: Int) async throws -> [MailMessage] {
        try await session { connection in
            let mailbox = isGmail ? try await allMailMailbox(connection) : "INBOX"
            _ = try await connection.command("EXAMINE \(IMAPConnection.quote(mailbox))")
            let uids = try await search(connection, isGmail ? "X-GM-RAW" : "TEXT", text: query)
            return try await fetch(connection, mailbox: mailbox, uids: uids.suffix(max), limit: 30_000).reversed()
        }
    }

    func message(_ id: MailID) async throws -> MailMessage {
        try await session { connection in
            _ = try await connection.command("EXAMINE \(IMAPConnection.quote(id.mailbox))")
            guard let message = try await fetch(connection, mailbox: id.mailbox, uids: [id.uid], limit: 300_000).first else {
                throw MailError(message: "That email no longer exists.")
            }
            return message
        }
    }

    /// Every message of a Gmail conversation, oldest first.
    func thread(_ threadID: String) async throws -> [MailMessage] {
        guard isGmail, threadID.allSatisfy(\.isNumber) else { throw MailError(message: "Threads only work for Gmail thread ids.") }
        return try await session { connection in
            let mailbox = try await allMailMailbox(connection)
            _ = try await connection.command("EXAMINE \(IMAPConnection.quote(mailbox))")
            let uids = try await search(connection, "X-GM-THRID \(threadID)")
            return try await fetch(connection, mailbox: mailbox, uids: uids.suffix(20), limit: 60_000)
        }
    }

    private func session<T>(_ body: (IMAPConnection) async throws -> T) async throws -> T {
        let connection = IMAPConnection(host: host)
        do {
            try await connection.login(username: username, password: password)
            let result = try await body(connection)
            await connection.close()
            return result
        } catch {
            await connection.close()
            throw error
        }
    }

    /// UIDs matching the criteria, ascending. `text` is appended as a quoted string, or a literal if it isn't ASCII.
    private func search(_ connection: IMAPConnection, _ criteria: String, text: String? = nil) async throws -> [Int] {
        let responses: [IMAPResponse]
        if let text, !text.allSatisfy(\.isASCII) {
            responses = try await connection.command("UID SEARCH CHARSET UTF-8 \(criteria)", literal: text)
        } else {
            responses = try await connection.command("UID SEARCH \(criteria)" + (text.map { " " + IMAPConnection.quote($0) } ?? ""))
        }
        return responses
            .filter { $0.line.hasPrefix("* SEARCH") }
            .flatMap { $0.line.dropFirst("* SEARCH".count).split(separator: " ").compactMap { Int($0) } }
            .sorted()
    }

    /// Gmail's "All Mail" folder, whose name depends on the account language ("[Gmail]/Alle Nachrichten").
    private func allMailMailbox(_ connection: IMAPConnection) async throws -> String {
        for response in try await connection.command("LIST \"\" \"*\"") where response.line.contains("\\All") {
            if let literal = response.literals.last { return String(decoding: literal, as: UTF8.self) }
            if let match = response.line.firstMatch(of: /"((?:[^"\\]|\\.)*)"$/) { return String(match.1) }
        }
        return "[Gmail]/All Mail"
    }

    private func fetch(_ connection: IMAPConnection, mailbox: String, uids: some Collection<Int>, limit: Int) async throws -> [MailMessage] {
        guard !uids.isEmpty else { return [] }
        let items = "UID FLAGS " + (isGmail ? "X-GM-THRID " : "") + "BODY.PEEK[]<0.\(limit)>"
        let responses = try await connection.command("UID FETCH \(uids.map(String.init).joined(separator: ",")) (\(items))")
        var messages: [(Int, MailMessage)] = []
        for response in responses where response.line.contains("FETCH") {
            guard let body = response.literals.first, let uid = response.line.firstMatch(of: /UID (\d+)/).flatMap({ Int($0.1) }) else { continue }
            var message = MailMessage.parse(body)
            message.id = MailID(account: account, uid: uid, mailbox: mailbox).string
            message.threadID = response.line.firstMatch(of: /X-GM-THRID (\d+)/).map { String($0.1) }
            message.unread = !response.line.contains("\\Seen")
            messages.append((uid, message))
        }
        return messages.sorted { $0.0 < $1.0 }.map(\.1)
    }
}

/// An email Claude wrote. Shown as a card in the chat; the user sends it from the iOS mail sheet.
struct EmailDraft: Codable, Hashable, Identifiable {
    var id = UUID()
    var from: String?
    var to: [String]
    var cc: [String]
    var subject: String
    var body: String
    var sent = false

    /// Fallback when Mail isn't set up on the phone.
    var mailtoURL: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = to.joined(separator: ",")
        components.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: body)]
            + (cc.isEmpty ? [] : [URLQueryItem(name: "cc", value: cc.joined(separator: ","))])
        return components.url
    }
}

/// The system mail sheet, filled in. Sends from the Mail app's account matching `draft.from` when there is one.
struct MailComposeView: UIViewControllerRepresentable {
    let draft: EmailDraft
    let onFinish: (_ sent: Bool) -> Void

    static var canSend: Bool { MFMailComposeViewController.canSendMail() }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let controller = MFMailComposeViewController()
        controller.mailComposeDelegate = context.coordinator
        controller.setToRecipients(draft.to)
        controller.setCcRecipients(draft.cc)
        controller.setSubject(draft.subject)
        controller.setMessageBody(draft.body, isHTML: false)
        if let from = draft.from { controller.setPreferredSendingEmailAddress(from) }
        return controller
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let onFinish: (Bool) -> Void

        init(onFinish: @escaping (Bool) -> Void) { self.onFinish = onFinish }

        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            onFinish(result == .sent)
        }
    }
}
