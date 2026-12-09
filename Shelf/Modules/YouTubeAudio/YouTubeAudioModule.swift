import SwiftUI

/// Saves the audio track of a YouTube video as .m4a, using yt-dlp running in the embedded Python.
/// See shelf_audio.py for how yt-dlp is loaded and how YouTube's JavaScript is run in JavaScriptCore.
struct YouTubeAudioModule: AppModule {
    let id = "ytaudio"
    let name = "YT Audio"
    let icon = "music.note"
    let tint = Color.red

    var rootView: AnyView { AnyView(YouTubeAudioView()) }
}

struct YouTubeAudioView: View {
    @State private var store = YouTubeAudioStore()
    @State private var link = ""

    var body: some View {
        List {
            Section {
                TextField("YouTube link", text: $link)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                HStack {
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { link = first }
                    }
                    .labelStyle(.iconOnly)
                    Spacer()
                    Button("Download audio") {
                        Task { await store.download(link); if store.error == nil { link = "" } }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(link.isEmpty || store.busy != nil || store.status?.ytdlp == nil)
                }
            }

            if let busy = store.busy {
                Section { Label { Text(busy) } icon: { ProgressView() } }
            }
            if let error = store.error {
                Section { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
            }

            Section("Downloads") {
                if store.files.isEmpty {
                    Text("Nothing yet. Files also appear in the Files app under Shelf › YouTube Audio.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.files, id: \.self) { file in
                    Button { store.togglePlay(file) } label: {
                        Label(file.deletingPathExtension().lastPathComponent,
                              systemImage: store.playing == file ? "stop.circle.fill" : "play.circle")
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { store.delete(file) }
                        ShareLink(item: file)
                    }
                }
            }

            Section("Engine") {
                LabeledContent("Python", value: store.status?.python ?? "–")
                LabeledContent("yt-dlp", value: store.status?.ytdlp ?? "–")
                Button("Update yt-dlp") { Task { await store.update() } }
                    .disabled(store.busy != nil)
                if let note = store.updateNote {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("YT Audio")
        .task { await store.start() }
        .onDisappear { store.stop() }
    }
}
