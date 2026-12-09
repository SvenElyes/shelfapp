import AVFoundation
import Foundation
import Observation

/// Talks to `shelf_audio.py` and keeps the list of downloaded files.
///
/// yt-dlp lives in Application Support as the single-file release from GitHub (a zip Python
/// imports from), so "Update" swaps that file; Python can't unload a module it already
/// imported, so a new version takes effect the next time the app starts.
@MainActor @Observable
final class YouTubeAudioStore {
    struct Status: Decodable { let python: String; let platform: String; let ytdlp: String? }
    struct Downloaded: Decodable { let title: String; let path: String }

    var status: Status?
    var busy: String?
    var error: String?
    var updateNote: String?
    var files: [URL] = []
    var playing: URL?

    private var player: AVAudioPlayer?

    static let releaseURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp")!

    static var supportDir: URL {
        URL.applicationSupportDirectory.appending(path: "YouTubeAudio", directoryHint: .isDirectory)
    }
    static var ytdlpFile: URL { supportDir.appending(path: "yt-dlp") }
    /// In Documents so the files show up in the Files app under Shelf.
    static var downloadsDir: URL { URL.documentsDirectory.appending(path: "YouTube Audio", directoryHint: .isDirectory) }

    private struct LoadArgs: Encodable { let ytdlp: String; let cache: String }
    private struct URLArgs: Encodable { let url: String; var dir: String? }

    func start() async {
        refreshFiles()
        guard status == nil else { return }
        await run("Starting Python…") {
            if !FileManager.default.fileExists(atPath: Self.ytdlpFile.path) {
                self.busy = "Downloading yt-dlp…"
                try await Self.downloadYTDLP()
            }
            try await self.load()
        }
    }

    func update() async {
        await run("Downloading the latest yt-dlp…") {
            let before = self.status?.ytdlp
            try await Self.downloadYTDLP()
            if before == nil {
                try await self.load()
            } else {
                self.updateNote = "Downloaded. Close and reopen Shelf to use the new version."
            }
        }
    }

    func download(_ link: String) async {
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return }
        await run("Downloading audio…") {
            try FileManager.default.createDirectory(at: Self.downloadsDir, withIntermediateDirectories: true)
            let _: Downloaded = try await PythonRuntime.call(
                "shelf_audio", "download", URLArgs(url: link, dir: Self.downloadsDir.path))
            self.refreshFiles()
        }
    }

    func refreshFiles() {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: Self.downloadsDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        files = urls
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.pathExtension != "part" }
            .sorted { modified($0) > modified($1) }
    }

    func delete(_ url: URL) {
        if playing == url { stop() }
        try? FileManager.default.removeItem(at: url)
        refreshFiles()
    }

    func togglePlay(_ url: URL) {
        if playing == url { stop(); return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            player = try AVAudioPlayer(contentsOf: url)
            player?.play()
            playing = url
        } catch {
            self.error = error.localizedDescription
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playing = nil
    }

    // MARK: -

    private func load() async throws {
        let cache = URL.cachesDirectory.appending(path: "yt-dlp").path
        status = try await PythonRuntime.call(
            "shelf_audio", "load", LoadArgs(ytdlp: Self.ytdlpFile.path, cache: cache))
    }

    private func run(_ label: String, _ work: @escaping () async throws -> Void) async {
        busy = label
        error = nil
        defer { busy = nil }
        do { try await work() } catch { self.error = error.localizedDescription }
    }

    private static func downloadYTDLP() async throws {
        let (temp, response) = try await URLSession.shared.download(from: releaseURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw PythonRuntime.Failure(message: "Couldn't download yt-dlp (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        _ = try FileManager.default.replaceItemAt(ytdlpFile, withItemAt: temp)
    }

    private func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}
