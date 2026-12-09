import Foundation

/// A CSV of everything a shuffle session saw and did: every sample from Spotify, how Shelf read it, and every command.
/// One file per session in `Documents/SpotifyLogs/` (visible in the Files app), so odd plays can be explained afterwards.
@MainActor
final class SpotifySessionLog {
    static var folder: URL { URL.documentsDirectory.appending(path: "SpotifyLogs") }

    private var handle: FileHandle?
    private(set) var url: URL?

    func begin(_ source: SpotifySource) {
        close()
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let stamp = Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))-\(minute: .twoDigits)-\(second: .twoDigits)", timeZone: .current, calendar: .current))
        let url = Self.folder.appending(path: "\(stamp) \(source.name.replacingOccurrences(of: "/", with: "-")).csv")
        FileManager.default.createFile(atPath: url.path(), contents: Data("time,kind,track,uri,progress_s,playing,shuffle,smart_shuffle,context,index,relation,detail\n".utf8))
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        self.url = url
        event("start", source.name)
    }

    func sample(_ state: SpotifyPlayback?, at: Date, index: Int?, relation: TrackRelation?, note: String = "") {
        guard let state else {
            write(at, "sample", [], note.isEmpty ? "nothing playing" : note)
            return
        }
        write(at, "sample", [
            state.track?.name ?? "", state.track?.uri ?? "", String(format: "%.1f", Double(state.progressMs) / 1000),
            state.isPlaying ? "1" : "0", state.shuffle ? "1" : "0", state.smartShuffle ? "1" : "0", state.contextURI ?? "",
            index.map(String.init) ?? "", relation.map { "\($0)" } ?? "",
        ], note)
    }

    func event(_ kind: String, _ detail: String) {
        write(.now, kind, [], detail)
    }

    func play(_ play: FinishedPlay) {
        write(.now, "logged", [play.track.name, play.track.uri, String(format: "%.1f", Double(play.positionMs) / 1000)],
              "\(play.outcome.rawValue)\(play.approximate ? " approximate" : "")\(play.tag.map { " index \($0.index)" } ?? " outside")")
    }

    func close() {
        try? handle?.close()
        handle = nil
    }

    private func write(_ at: Date, _ kind: String, _ fields: [String], _ detail: String) {
        guard let handle else { return }
        var columns = fields + Array(repeating: "", count: max(0, 9 - fields.count))
        columns.append(detail)
        func quote(_ s: String) -> String { s.contains(where: { $0 == "," || $0 == "\"" }) ? "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\"" : s }
        let line = ([at.formatted(.iso8601.time(includingFractionalSeconds: true)), kind] + columns).map(quote).joined(separator: ",") + "\n"
        try? handle.write(contentsOf: Data(line.utf8))
    }
}
