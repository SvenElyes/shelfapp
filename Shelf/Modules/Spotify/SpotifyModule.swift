import SwiftData
import SwiftUI

/// A Spotify remote with a truly random shuffle and an exact log of every skip. Spotify itself plays the audio
/// (third-party apps can't stream it); Shelf decides the order and watches what happens.
struct SpotifyModule: AppModule {
    let id = "spotify"
    let name = "Shuffle"
    let icon = "shuffle"
    let tint = Color.green

    var rootView: AnyView { AnyView(SpotifyHomeView().modelContainer(Self.container)) }

    static let container: ModelContainer = {
        do {
            return try ModelContainer(for: SpotifyPlay.self, configurations: ModelConfiguration("Spotify"))
        } catch {
            fatalError("Spotify store failed to open: \(error)")
        }
    }()
}

/// The user's playlists, loaded once per app run.
@MainActor @Observable
final class SpotifyLibrary {
    static let shared = SpotifyLibrary()

    private(set) var playlists: [SpotifyPlaylist] = []
    private(set) var likedCount: Int?
    private(set) var userID: String?
    private(set) var error: String?
    private(set) var isLoading = false
    private var loaded = false

    /// Playlists Spotify lets Shelf read the songs of: ones you made or collaborate on.
    var readable: [SpotifyPlaylist] { playlists.filter { $0.ownerID == userID || $0.collaborative } }
    var others: [SpotifyPlaylist] { playlists.filter { $0.ownerID != userID && !$0.collaborative } }

    func load(force: Bool = false) async {
        guard force || !loaded, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let api = SpotifyAuth.shared.api
        do {
            async let user = api.currentUserID()
            async let lists = api.playlists()
            async let liked = api.likedCount()
            (userID, playlists, likedCount) = try await (user, lists, liked)
            loaded = true
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func clear() {
        playlists = []
        likedCount = nil
        userID = nil
        loaded = false
    }
}

struct SpotifyHomeView: View {
    @AppStorage(SpotifyAuth.clientIDKey) private var clientID = ""
    private var auth = SpotifyAuth.shared

    var body: some View {
        if clientID.trimmingCharacters(in: .whitespaces).isEmpty {
            SpotifySetupView()
        } else if !auth.isSignedIn {
            SpotifySignInView()
        } else {
            SpotifyMainView()
        }
    }
}

// MARK: - Main

private struct SpotifyMainView: View {
    private var player = SpotifyPlayer.shared
    private var library = SpotifyLibrary.shared
    @State private var queues: [String: ShuffleQueue] = [:]
    @AppStorage(SpotifyPlayer.deviceKey) private var deviceName = ""

    var body: some View {
        List {
            NowPlayingSection(player: player)

            Section {
                NavigationLink {
                    SpotifyDevicesView()
                } label: {
                    LabeledContent {
                        Text(deviceName.isEmpty ? "This iPhone" : deviceName)
                    } label: {
                        Label("Play on", systemImage: deviceName.isEmpty ? "iphone" : "hifispeaker")
                    }
                }
            }

            Section {
                sourceRow(.liked, count: library.likedCount, image: nil)
                ForEach(library.readable) { playlist in
                    sourceRow(SpotifySource(id: playlist.id, name: playlist.name), count: playlist.trackCount, image: playlist.imageURL)
                }
            } header: {
                Text("Shuffle")
            } footer: {
                if !library.others.isEmpty {
                    Text("\(library.others.count) playlists by others aren't listed: Spotify only lets apps read playlists you made. Copy one into your own playlist to shuffle it.")
                }
            }

            Section("Your listening") {
                NavigationLink {
                    SpotifyStatsView().modelContainer(SpotifyModule.container)  // pushed screens don't inherit the module's container
                } label: {
                    Label("Skip stats", systemImage: "chart.bar.xaxis")
                }
                NavigationLink {
                    SpotifyHistoryView().modelContainer(SpotifyModule.container)  // pushed screens don't inherit the module's container
                } label: {
                    Label("History", systemImage: "list.bullet.rectangle")
                }
            }

            Section {
                NavigationLink {
                    SpotifySettingsView()
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        .overlay {
            if library.isLoading && library.playlists.isEmpty { ProgressView() }
        }
        .refreshable { await library.load(force: true) }
        .task { await library.load() }
        .onAppear { queues = QueueStore.all() }
        .onChange(of: player.queue) { queues = QueueStore.all() }
    }

    private func sourceRow(_ source: SpotifySource, count: Int?, image: URL?) -> some View {
        let queue = queues[source.id]
        let isPlaying = player.isActive && player.source == source
        return Button {
            Task { await player.start(source) }
        } label: {
            HStack(spacing: 12) {
                Group {
                    if let image {
                        AsyncImage(url: image) { $0.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.2) }
                    } else {
                        Image(systemName: "heart.fill").foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 2) {
                    Text(source.name).foregroundStyle(isPlaying ? .green : .primary)
                    Group {
                        if let queue, queue.position > 0 {
                            Text("Song \(min(queue.position + 1, queue.count)) of \(queue.count) · round \(queue.pass)")
                        } else if let count {
                            Text("\(count) songs")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: isPlaying ? "waveform" : "play.circle")
                    .foregroundStyle(isPlaying ? .green : .secondary)
                    .symbolEffect(.variableColor, isActive: isPlaying && player.playback?.isPlaying == true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(player.isStarting)
        .contextMenu {
            if queue != nil {
                Button("New random order", systemImage: "shuffle") {
                    Task {
                        await player.reshuffle(source)
                        queues = QueueStore.all()
                    }
                }
            }
        }
    }
}

private struct NowPlayingSection: View {
    let player: SpotifyPlayer

    var body: some View {
        Section {
            if let message = player.status {
                HStack {
                    if player.isStarting { ProgressView().padding(.trailing, 4) }
                    Text(message).foregroundStyle(.secondary)
                }
            }
            if let error = player.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let playback = player.playback, let track = playback.track {
                nowPlaying(playback, track)
            } else if player.status == nil && player.error == nil {
                Text("Pick something below to shuffle. Spotify plays it; Shelf picks the order and logs what you skip.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func nowPlaying(_ playback: SpotifyPlayback, _ track: SpotifyTrack) -> some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                AsyncImage(url: track.imageURL) { $0.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.2) }
                    .frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.name).font(.headline).lineLimit(2)
                    Text(track.artistLine).foregroundStyle(.secondary).lineLimit(1)
                    if player.isActive, let queue = player.queue, let index = player.currentIndex {
                        let tag = queue.tag(for: index)
                        Text("Song \(tag.index + 1) of \(tag.sourceSize) · round \(tag.pass)")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if !player.isActive {
                        Text("Not shuffling: nothing is logged").font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 0)
            }

            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = playback.isPlaying ? Int(context.date.timeIntervalSince(player.playbackAt) * 1000) : 0
                let progress = min(track.durationMs, playback.progressMs + elapsed)
                VStack(spacing: 4) {
                    ProgressView(value: Double(progress), total: Double(track.durationMs)).tint(.green)
                    HStack {
                        Text(SpotifyFormat.time(progress))
                        Spacer()
                        Text("−" + SpotifyFormat.time(track.durationMs - progress))
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 44) {
                Button { Task { await player.previous() } } label: { Image(systemName: "backward.fill") }
                Button { Task { await player.togglePlay() } } label: {
                    Image(systemName: playback.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 52))
                }
                Button { Task { await player.next() } } label: { Image(systemName: "forward.fill") }
            }
            .font(.title2)
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)

            if player.isActive {
                SessionSummary(plays: player.sessionPlays)
                let upNext = player.upNext(3)
                if !upNext.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Up next").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(upNext, id: \.uri) { song in
                            Text("\(song.name) · \(song.artistLine)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("Stop shuffle", systemImage: "stop.fill", role: .destructive) { Task { await player.stop() } }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
            }
            if let device = playback.deviceName {
                Label(device, systemImage: "hifispeaker").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}

/// Where Spotify plays: this iPhone by default, or any Spotify Connect device (TV, speaker, computer).
private struct SpotifyDevicesView: View {
    @AppStorage(SpotifyPlayer.deviceKey) private var deviceName = ""
    private var player = SpotifyPlayer.shared

    private var others: [SpotifyDevice] {
        let phone = SpotifyPlayer.pick("", from: player.devices)
        return player.devices.filter { $0 != phone }
    }

    var body: some View {
        List {
            Section {
                row(name: "", title: "This iPhone", icon: "iphone", active: SpotifyPlayer.pick("", from: player.devices)?.isActive == true)
            } footer: {
                Text("If Spotify isn't open on this iPhone, Shelf opens it for a moment so it can play here.")
            }
            Section {
                ForEach(others, id: \.id) { device in
                    row(name: device.name, title: device.name, icon: icon(device.type), active: device.isActive)
                }
                if others.isEmpty {
                    Text("No other devices right now. TVs and speakers show up here while they're on and signed in to Spotify.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Other devices")
            } footer: {
                if player.isActive { Text("Picking a device moves the music there; the shuffle and the log carry on.") }
            }
        }
        .navigationTitle("Play on")
        .refreshable { await player.loadDevices() }
        .task { await player.loadDevices() }
    }

    private func row(name: String, title: String, icon: String, active: Bool) -> some View {
        Button {
            deviceName = name
            Task { await player.choose(device: name) }
        } label: {
            HStack {
                Label(title, systemImage: icon)
                if active { Text("playing").font(.caption).foregroundStyle(.green) }
                Spacer()
                if deviceName == name { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func icon(_ type: String) -> String {
        switch type {
        case "TV": "tv"
        case "Computer": "laptopcomputer"
        case "Smartphone": "iphone"
        case "Tablet": "ipad"
        case "Speaker", "AVR", "STB", "AudioDongle", "CastAudio": "hifispeaker"
        default: "speaker.wave.2"
        }
    }
}

/// What this session logged so far, newest first: proof that skips are being recorded.
private struct SessionSummary: View {
    let plays: [FinishedPlay]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let shuffle = plays.filter { $0.tag != nil }
            let skipped = shuffle.filter { $0.outcome == .skipped }.count
            let finished = shuffle.filter { $0.outcome == .completed }.count
            Text(plays.isEmpty ? "Logging: nothing finished yet" : "This session: \(skipped) skipped · \(finished) finished")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(Array(plays.suffix(3).reversed().enumerated()), id: \.offset) { _, play in
                HStack(spacing: 6) {
                    Image(systemName: play.outcome == .skipped ? "forward.end.fill" : play.outcome == .completed ? "checkmark.circle.fill"
                          : play.outcome == .restarted ? "arrow.counterclockwise" : "circle")
                        .foregroundStyle(play.outcome == .skipped ? .orange : play.outcome == .completed ? .green : .secondary)
                        .frame(width: 16)
                    Text(play.track.name).lineLimit(1)
                    Spacer()
                    Text(describe(play)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func describe(_ play: FinishedPlay) -> String {
        let mark = play.approximate ? "≈ " : ""
        let outside = play.tag == nil ? " · outside" : ""
        let point = play.positionBoundMs > 0 ? "under \(SpotifyFormat.time(play.positionBoundMs + 999))" : "at \(mark)\(SpotifyFormat.time(play.positionMs))"
        switch play.outcome {
        case .skipped: return "skipped \(point)\(outside)"
        case .completed: return "finished\(outside)"
        case .restarted: return "restarted at \(SpotifyFormat.time(play.positionMs))\(outside)"
        default: return play.outcome.label.lowercased() + outside
        }
    }
}

// MARK: - Setup and sign-in

private struct SpotifySetupView: View {
    @AppStorage(SpotifyAuth.clientIDKey) private var clientID = ""
    @State private var draft = ""

    var body: some View {
        Form {
            Section {
                Text("Shelf talks to Spotify through your own (free) developer app. One-time setup, about 3 minutes. Spotify Premium is needed.")
            }
            Section("1. Create the app") {
                Link(destination: URL(string: "https://developer.spotify.com/dashboard")!) {
                    Label("Open the Spotify developer dashboard", systemImage: "safari")
                }
                Text("Log in with your Spotify account, accept the terms, and tap **Create app**. Name and description can be anything.")
            }
            Section {
                HStack {
                    Text(SpotifyAuth.redirectURI).font(.callout.monospaced()).textSelection(.enabled)
                    Spacer()
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = SpotifyAuth.redirectURI }
                        .labelStyle(.iconOnly)
                }
                Text("Under **APIs used**, tick **Web API**. Then save.")
            } header: {
                Text("2. Redirect URI")
            } footer: {
                Text("Paste this exactly as the Redirect URI and tap Add.")
            }
            Section {
                TextField("Client ID", text: $draft)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .font(.body.monospaced())
                Button("Save") { clientID = draft.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .disabled(draft.trimmingCharacters(in: .whitespaces).count < 20)
            } header: {
                Text("3. Client ID")
            } footer: {
                Text("Open your app in the dashboard, go to **Settings**, and copy the Client ID. There's no secret to copy.")
            }
        }
    }
}

private struct SpotifySignInView: View {
    @AppStorage(SpotifyAuth.clientIDKey) private var clientID = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        ContentUnavailableView {
            Label("Sign in to Spotify", systemImage: "music.note")
        } description: {
            Text("Shelf needs to see what's playing and control playback.")
            if let error { Text(error).foregroundStyle(.orange) }
        } actions: {
            Button {
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        try await SpotifyAuth.shared.signIn()
                        error = nil
                    } catch let failure as NSError where failure.domain == "com.apple.AuthenticationServices.WebAuthenticationSession" {
                        error = nil  // closed the sheet
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            } label: {
                if busy { ProgressView() } else { Text("Sign in") }
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(busy)
            Button("Change Client ID") { clientID = "" }
                .font(.footnote)
        }
    }
}

private struct SpotifySettingsView: View {
    @AppStorage(SpotifyAuth.clientIDKey) private var clientID = ""
    @AppStorage(SpotifyPlayer.crossfadeKey) private var crossfade = 0
    private var auth = SpotifyAuth.shared

    var body: some View {
        Form {
            Section {
                Stepper("Crossfade: \(crossfade) s", value: $crossfade, in: 0...12)
            } footer: {
                Text("Set this to Spotify's crossfade (Settings → Playback). With crossfade on, a song makes way before its very end; this keeps those from counting as skips. A song that ends within 5 s of its end counts as finished either way. Every play stores its exact position, so nothing is lost.")
            }
            Section {
                let logs = (try? FileManager.default.contentsOfDirectory(at: SpotifySessionLog.folder, includingPropertiesForKeys: nil))?
                    .filter { $0.pathExtension == "csv" }.sorted { $0.lastPathComponent > $1.lastPathComponent } ?? []
                if let latest = logs.first {
                    ShareLink(item: latest) { Label("Share latest session log", systemImage: "doc.text") }
                }
                LabeledContent("Session logs", value: "\(logs.count)")
            } header: {
                Text("Diagnostics")
            } footer: {
                Text("Every shuffle writes a log of what Spotify reported and how Shelf read it (Files app → On My iPhone → Shelf → SpotifyLogs). Handy if a play looks wrong.")
            }
            Section {
                LabeledContent("Client ID", value: String(clientID.prefix(8)) + "…")
                if let expires = auth.expiresAt {
                    LabeledContent("Sign in again by", value: expires.formatted(date: .abbreviated, time: .omitted))
                }
                Button("Sign out", role: .destructive) {
                    Task {
                        if SpotifyPlayer.shared.isActive { await SpotifyPlayer.shared.stop() }
                        auth.signOut()
                        SpotifyLibrary.shared.clear()
                    }
                }
            } footer: {
                Text("Spotify ends app sign-ins after 6 months; Shelf will ask you to sign in again then.")
            }
        }
        .navigationTitle("Settings")
    }
}

enum SpotifyFormat {
    /// "3:07".
    static func time(_ ms: Int) -> String {
        let seconds = max(0, ms / 1000)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }
}
