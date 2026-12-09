import Foundation

/// Dates as Claude writes them: "2026-10-27", "2026-10-27T18:00", "2026-10-27T18:00:00", with or without an offset.
enum AssistantDates {
    static func parse(_ text: String?) -> Date? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if let date = try? Date(text, strategy: .iso8601) { return date }
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .current
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    static func isDateOnly(_ text: String?) -> Bool {
        text?.count == 10
    }

    /// An end given as a plain date means "through that day".
    static func endIfDateOnly(_ date: Date, _ text: String?) -> Date {
        isDateOnly(text) ? date.addingTimeInterval(86400) : date
    }

    /// "2026-10-27T18:00:00+01:00" in the phone's time zone.
    static func iso(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current))
    }

    /// "2026-10-27" in the phone's time zone.
    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
