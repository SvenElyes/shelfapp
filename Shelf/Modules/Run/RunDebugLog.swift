import CoreLocation
import Foundation

/// Raw data from one run, for checking the pace logic after a real run.
/// Written as CSV files to Documents/RunLogs/<start time>/ when the run ends (saved or discarded).
struct RunDebugLog {
    /// One GPS update and what the distance logic did with it.
    struct GPS {
        /// Active seconds into the run.
        var time: TimeInterval
        var date: Date
        var lat: Double
        var lon: Double
        var accuracy: Double
        var speed: Double
        var speedAccuracy: Double
        var course: Double
        var altitude: Double
        /// A `DistanceTracker.Verdict`, or "stale" (a cached reading from before the run, ignored entirely).
        var verdict: String

        var location: CLLocation {
            CLLocation(
                coordinate: .init(latitude: lat, longitude: lon), altitude: altitude,
                horizontalAccuracy: accuracy, verticalAccuracy: -1, course: course, speed: speed, timestamp: date
            )
        }
    }

    /// The pace calculation, once per second.
    struct Tick {
        var time: TimeInterval
        var date: Date
        /// Smoothed-position distance (what the app uses) and speed-integrated distance (for comparison).
        var distance: Double
        var speedDistance: Double
        var positionPace: Double?
        /// Average GPS speed (m/s) over the pace window, and how many readings it's based on.
        var windowSpeed: Double?
        var speedSamples: Int
        var pace: Double?
        var source: String?
        var target: Int?
        var status: String?
        var step: Int
        var heartRate: Double?
    }

    struct Event {
        var time: TimeInterval
        var date: Date
        var text: String
    }

    var gps: [GPS] = []
    var ticks: [Tick] = []
    var events: [Event] = []

    static let folder = URL.documentsDirectory.appending(path: "RunLogs")

    static func directory(for start: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return folder.appending(path: formatter.string(from: start))
    }

    /// The one-file export of the run that started at `start`, if it was logged.
    static func shareFile(for start: Date) -> URL? {
        let url = directory(for: start).appending(path: shareFileName(for: start))
        // path() would percent-encode the spaces in the name and never match.
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    /// The GPS readings logged for the run that started at `start`, read back from its gps CSV.
    static func gpsReadings(for start: Date) -> [GPS]? {
        let directory = directory(for: start)
        let url = directory.appending(path: "\(directory.lastPathComponent)-gps.csv")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text.split(separator: "\n").dropFirst().compactMap { line in
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 10, let time = Double(f[0]), let date = try? Date(f[1], strategy: .iso8601),
                  let lat = Double(f[2]), let lon = Double(f[3]), let accuracy = Double(f[4]), let speed = Double(f[5]),
                  let speedAccuracy = Double(f[6]), let course = Double(f[7]), let altitude = Double(f[8])
            else { return nil }
            return GPS(
                time: time, date: date, lat: lat, lon: lon, accuracy: accuracy, speed: speed,
                speedAccuracy: speedAccuracy, course: course, altitude: altitude, verdict: f[9]
            )
        }
    }

    /// "Run 2026-10-27 11-55.csv", the name people see when it's shared.
    private static func shareFileName(for start: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm"
        return "Run \(formatter.string(from: start)).csv"
    }

    /// Writes the three detailed files (gps, ticks, events) plus the combined one for sharing.
    func write(to directory: URL, start: Date) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let prefix = directory.lastPathComponent

        try combined().write(to: directory.appending(path: Self.shareFileName(for: start)), atomically: true, encoding: .utf8)

        try csv(
            "time,date,lat,lon,accuracy,speed,speed_accuracy,course,altitude,verdict",
            gps.map {
                [n($0.time, 1), $0.date.ISO8601Format(), n($0.lat, 6), n($0.lon, 6), n($0.accuracy, 1),
                 n($0.speed, 2), n($0.speedAccuracy, 2), n($0.course, 0), n($0.altitude, 1), $0.verdict]
            }
        ).write(to: directory.appending(path: "\(prefix)-gps.csv"), atomically: true, encoding: .utf8)

        try csv(
            "time,distance,speed_distance,position_pace,window_speed,speed_samples,pace,source,target,status,step,heart_rate",
            ticks.map {
                [n($0.time, 0), n($0.distance, 1), n($0.speedDistance, 1), n($0.positionPace, 1), n($0.windowSpeed, 2), "\($0.speedSamples)",
                 n($0.pace, 1), $0.source ?? "", $0.target.map(String.init) ?? "", $0.status ?? "", "\($0.step)", n($0.heartRate, 0)]
            }
        ).write(to: directory.appending(path: "\(prefix)-ticks.csv"), atomically: true, encoding: .utf8)

        try csv(
            "time,date,event",
            events.map { [n($0.time, 1), $0.date.ISO8601Format(), quoted($0.text)] }
        ).write(to: directory.appending(path: "\(prefix)-events.csv"), atomically: true, encoding: .utf8)
    }

    /// One row per second: the pace calculation, the latest GPS reading at that moment,
    /// and whatever happened since the previous row (cues, steps), joined with " | ".
    private func combined() -> String {
        // Local time, so it matches the watch on your wrist when reading the spreadsheet.
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var gpsIndex = -1
        var eventIndex = 0
        let rows = ticks.enumerated().map { index, tick in
            while gpsIndex + 1 < gps.count, gps[gpsIndex + 1].time <= tick.time { gpsIndex += 1 }
            let reading = gpsIndex >= 0 ? gps[gpsIndex] : nil

            // The last row also takes events after the final tick, like "end".
            var happened: [String] = []
            while eventIndex < events.count, events[eventIndex].time <= tick.time || index == ticks.count - 1 {
                happened.append(events[eventIndex].text)
                eventIndex += 1
            }

            return [
                n(tick.time, 0), clock.string(from: tick.date), "\(tick.step)", n(tick.distance, 1), n(tick.speedDistance, 1),
                RunFormat.pace(tick.pace), n(tick.pace, 1), tick.source ?? "", n(tick.positionPace, 1),
                n(tick.windowSpeed.flatMap { $0 >= 0.5 ? 1000 / $0 : nil }, 1), n(tick.windowSpeed, 2), "\(tick.speedSamples)",
                tick.target.map { RunFormat.pace(Double($0)) } ?? "", tick.status ?? "", n(tick.heartRate, 0),
                n(reading?.lat, 6), n(reading?.lon, 6), n(reading?.accuracy, 1), n(reading?.speed, 2),
                n(reading?.speedAccuracy, 2), n(reading?.altitude, 1), reading?.verdict ?? "",
                happened.isEmpty ? "" : quoted(happened.joined(separator: " | ")),
            ]
        }
        return csv(
            "time_s,clock,step,distance_m,speed_distance_m,pace,pace_s_per_km,pace_source,position_pace_s,speed_pace_s,window_speed_ms,speed_samples,"
                + "target,status,heart_rate,lat,lon,gps_accuracy_m,gps_speed_ms,gps_speed_accuracy_ms,altitude_m,gps_verdict,events",
            rows
        )
    }

    private func quoted(_ text: String) -> String {
        "\"\(text.replacing("\"", with: "\"\""))\""
    }

    private func csv(_ header: String, _ rows: [[String]]) -> String {
        ([header] + rows.map { $0.joined(separator: ",") }).joined(separator: "\n") + "\n"
    }

    private func n(_ value: Double?, _ decimals: Int) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.\(decimals)f", value)
    }
}
