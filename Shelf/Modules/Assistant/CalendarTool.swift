import EventKit
import Foundation

/// Apple Calendar through EventKit: every calendar on the phone, no iCloud password needed
/// (replaces the CalDAV code in `claude-assistant/src/tools/calendar.py`).
@MainActor
final class CalendarTool {
    private let store = EKEventStore()

    struct CalendarError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func ensureAccess() async throws {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return
        case .notDetermined: if try await store.requestFullAccessToEvents() { return }
        default: break
        }
        throw CalendarError(message: "No calendar access. Allow it in Settings → Apps → Shelf → Calendars → Full Access.")
    }

    func writableCalendarNames() -> [String] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        return store.calendars(for: .event).filter(\.allowsContentModifications).map(\.title)
    }

    func events(from start: Date, to end: Date) async throws -> [EKEvent] {
        try await ensureAccess()
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).sorted { $0.startDate < $1.startDate }
    }

    func json(_ event: EKEvent) -> JSONValue {
        [
            "id": .string(Self.id(of: event)),
            "title": .string(event.title ?? ""),
            "start": event.isAllDay ? .string(AssistantDates.day(event.startDate)) : .string(AssistantDates.iso(event.startDate)),
            "end": event.isAllDay ? nil : .string(AssistantDates.iso(event.endDate)),
            "all_day": .bool(event.isAllDay),
            "location": JSONValue(event.location),
            "notes": JSONValue(event.notes.map { String($0.prefix(500)) }),
            "calendar": JSONValue(event.calendar?.title),
            "repeats": .bool(event.hasRecurrenceRules),
        ]
    }

    /// Event identifier plus start time, so one occurrence of a repeating event can be found again.
    private static func id(of event: EKEvent) -> String {
        "\(event.eventIdentifier ?? "")@\(Int(event.startDate.timeIntervalSince1970))"
    }

    private func event(withID id: String) async throws -> EKEvent {
        try await ensureAccess()
        let parts = id.split(separator: "@")
        let identifier = parts.count > 1 ? parts.dropLast().joined(separator: "@") : id
        if parts.count > 1, let seconds = TimeInterval(parts.last!) {
            let start = Date(timeIntervalSince1970: seconds)
            let predicate = store.predicateForEvents(withStart: start.addingTimeInterval(-60), end: start.addingTimeInterval(86400), calendars: nil)
            if let match = store.events(matching: predicate).first(where: {
                $0.eventIdentifier == identifier && abs($0.startDate.timeIntervalSince(start)) < 1
            }) {
                return match
            }
        }
        guard let event = store.event(withIdentifier: identifier) else {
            throw CalendarError(message: "No event found with id '\(id)'. Call get_calendar_events for current ids.")
        }
        return event
    }

    private func calendar(named name: String?) throws -> EKCalendar {
        let writable = store.calendars(for: .event).filter(\.allowsContentModifications)
        let wanted = (name ?? "privat").lowercased()
        if let match = writable.first(where: { $0.title.lowercased() == wanted }) { return match }
        if name == nil, let fallback = store.defaultCalendarForNewEvents { return fallback }
        throw CalendarError(message: "Unknown calendar '\(name ?? "")'. Valid: \(writable.map(\.title).joined(separator: ", "))")
    }

    func create(title: String, start: String, end: String?, location: String?, notes: String?, calendarName: String?) async throws -> String {
        try await ensureAccess()
        guard let startDate = AssistantDates.parse(start) else { throw CalendarError(message: "Can't read start date '\(start)'.") }
        let event = EKEvent(eventStore: store)
        event.title = title
        event.calendar = try calendar(named: calendarName)
        if AssistantDates.isDateOnly(start) {
            event.isAllDay = true
            event.startDate = startDate
            event.endDate = AssistantDates.parse(end) ?? startDate
        } else {
            event.startDate = startDate
            event.endDate = AssistantDates.parse(end) ?? startDate.addingTimeInterval(3600)
        }
        event.location = location
        event.notes = notes
        try store.save(event, span: .thisEvent, commit: true)
        return Self.id(of: event)
    }

    func update(id: String, title: String?, start: String?, end: String?, location: String?, notes: String?) async throws {
        let event = try await event(withID: id)
        if let title { event.title = title }
        if let start = AssistantDates.parse(start) {
            // Keep the length when only the start moves.
            let duration = event.endDate.timeIntervalSince(event.startDate)
            event.startDate = start
            if end == nil { event.endDate = start.addingTimeInterval(duration) }
        }
        if let end = AssistantDates.parse(end) { event.endDate = end }
        if let location { event.location = location }
        if let notes { event.notes = notes }
        try store.save(event, span: .thisEvent, commit: true)
    }

    func delete(id: String) async throws {
        try store.remove(try await event(withID: id), span: .thisEvent, commit: true)
    }

    /// Whether an event whose title contains `titled` overlaps the given time (to avoid logging a LoL session twice).
    func hasEvent(titled text: String, start: String, end: String) async throws -> Bool {
        guard let startDate = AssistantDates.parse(start), let endDate = AssistantDates.parse(end) else { return false }
        return try await events(from: startDate, to: endDate).contains { ($0.title ?? "").localizedCaseInsensitiveContains(text) }
    }
}
