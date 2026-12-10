import Foundation
import Observation
import SwiftData

/// Heart rate without HealthKit (free Apple Developer accounts can't use it).
///
/// Apple's Shortcuts app can read Health, so the "Shelf Heart Rate" shortcut (set up as
/// described in the README) reads the last day's heart rate readings and sends them back as
/// `shelf://run/heartrate?samples=<ISO 8601 date>;<bpm>\n…`. They're matched to saved runs by
/// time. The readings come from whatever recorded them, e.g. a Fitness app workout run alongside.
@MainActor @Observable
final class HeartRateImport {
    static let shared = HeartRateImport()
    static let shortcutURL = URL(string: "shortcuts://run-shortcut?name=Shelf%20Heart%20Rate")!

    /// Outcome of the last import, shown on the run summary.
    private(set) var message: String?

    func handle(_ url: URL, context: ModelContext) {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let samples = Self.parse(query?.first { $0.name == "samples" }?.value ?? "")
        let runs = (try? context.fetch(FetchDescriptor<RunRecord>())) ?? []

        var updated = 0
        var unreadable = 0
        for run in runs where samples.contains(where: { run.timeRange.contains($0.date) }) {
            do {
                try run.applyHeartRate(samples)
                updated += 1
            } catch {
                unreadable += 1  // its saved details can't be read; left unchanged
            }
        }

        let skipped = switch unreadable {
        case 0: ""
        case 1: " 1 run was skipped because its saved data can't be read."
        default: " \(unreadable) runs were skipped because their saved data can't be read."
        }
        message = if updated > 0 {
            "Heart rate added to \(updated == 1 ? "1 run" : "\(updated) runs")." + skipped
        } else if unreadable > 0 {
            "No heart rate added." + skipped
        } else if samples.isEmpty {
            "The shortcut sent no heart rate readings. Was a Fitness app workout running with your AirPods in?"
        } else {
            "Got \(samples.count) readings, but none during a saved run."
        }
    }

    /// One reading per line: `<ISO 8601 date>;<bpm>`. Lines that don't parse are skipped.
    static func parse(_ text: String) -> [HeartRateSample] {
        let dates = ISO8601DateFormatter()
        let fractionalDates = ISO8601DateFormatter()
        fractionalDates.formatOptions.insert(.withFractionalSeconds)

        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: ";", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let dateText = parts[0].trimmingCharacters(in: .whitespaces)
            // Shortcuts may add a unit ("152 count/min") or a decimal comma, so take the first number.
            guard let date = dates.date(from: dateText) ?? fractionalDates.date(from: dateText),
                  let number = parts[1].firstMatch(of: /\d+([.,]\d+)?/),
                  let bpm = Double(number.output.0.replacing(",", with: "."))
            else { return nil }
            return HeartRateSample(date: date, bpm: bpm)
        }
    }
}
