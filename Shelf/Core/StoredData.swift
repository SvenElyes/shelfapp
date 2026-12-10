import Foundation
import Observation
import os

/// Rules for data the app saves (JSON inside SwiftData records, JSON files, SwiftData stores):
/// - Data that can't be read is never overwritten. Records refuse changes (`StoredDataError`); files and stores
///   are moved aside (`<name>.broken-<time>`) and kept, so they can be recovered by hand.
/// - Whenever something is moved aside, the user is told once (`StorageNotices`).
/// - Fields added to saved types must be optional, so old data still loads (see `StoredDataTests`).
enum StoredData {
    static let log = Logger(subsystem: "com.elyles.shelf", category: "storage")

    /// "2026-12-10-134502", for the name of a file that was set aside.
    static func timestamp(_ date: Date = .now) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: date)
    }
}

/// A change was refused because the saved data it would replace couldn't be read.
struct StoredDataError: LocalizedError {
    /// What couldn't be read, e.g. "this workout's steps".
    let what: String

    var errorDescription: String? {
        "Shelf couldn't read \(what), so nothing was changed. The saved data is kept as it is."
    }
}

/// Things the user should hear about once: saved data that couldn't be read and was set aside.
/// Shown as an alert by the home screen (`ShelfView`).
@MainActor @Observable
final class StorageNotices {
    static let shared = StorageNotices()

    private(set) var pending: [String] = []

    func add(_ message: String) {
        StoredData.log.error("\(message, privacy: .public)")
        pending.append(message)
    }

    func dismissFirst() {
        if !pending.isEmpty { pending.removeFirst() }
    }
}

/// A JSON file the app saves to. Loading never leads to overwriting: a file that exists but can't be read
/// is renamed to `<name>.broken-<time>.json` first, so the next save starts a new file next to it.
struct JSONFile<Value: Codable>: Sendable {
    let url: URL
    /// What the file holds, for the notice, e.g. "your Assistant chat".
    let title: String

    /// The saved value, or nil when there's no file yet or it couldn't be read (then it was set aside).
    func load() -> Value? {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        do {
            return try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
        } catch {
            StoredData.log.error("Couldn't read \(url.lastPathComponent, privacy: .public): \(error, privacy: .public)")
            setAside()
            return nil
        }
    }

    func save(_ value: Value) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
        } catch {
            StoredData.log.error("Couldn't save \(url.lastPathComponent, privacy: .public): \(error, privacy: .public)")
        }
    }

    /// "assistant-chat.json" → "assistant-chat.broken-2026-12-10-134502.json"
    static func brokenURL(for url: URL, at date: Date = .now) -> URL {
        let name = url.deletingPathExtension().lastPathComponent + ".broken-" + StoredData.timestamp(date)
        return url.deletingLastPathComponent().appending(path: name).appendingPathExtension(url.pathExtension)
    }

    private func setAside() {
        let target = Self.brokenURL(for: url)
        let title = title
        do {
            try FileManager.default.moveItem(at: url, to: target)
            Task { @MainActor in
                StorageNotices.shared.add(
                    "Shelf couldn't read \(title), so it started fresh. The old file was kept as \(target.lastPathComponent), not deleted."
                )
            }
        } catch {
            // Couldn't move it: leave it and say so; the next save would replace it.
            StoredData.log.fault("Couldn't set aside \(url.lastPathComponent, privacy: .public): \(error, privacy: .public)")
            Task { @MainActor in
                StorageNotices.shared.add("Shelf couldn't read \(title) and couldn't set it aside. It may be replaced on the next save.")
            }
        }
    }
}
