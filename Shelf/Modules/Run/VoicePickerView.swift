import AVFoundation
import SwiftUI

/// Pick the coaching voice. Tapping a voice selects it and plays a sample.
struct VoicePickerView: View {
    @AppStorage(VoiceCoach.voiceKey) private var selectedID = ""
    @State private var voices: [AVSpeechSynthesisVoice] = []
    @State private var coach = VoiceCoach()
    @State private var personalVoice = AVSpeechSynthesizer.personalVoiceAuthorizationStatus
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let current = VoiceCoach.chosenVoice?.identifier
        List {
            Section {
                ForEach(voices, id: \.identifier) { voice in
                    Button {
                        selectedID = voice.identifier
                        coach.voice = voice
                        coach.say("Kilometer 2. Pace 5 32. You're on pace, keep it up.", interrupting: true)
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(voice.name)
                                Text(detail(voice)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if voice.identifier == current {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text("Tap a voice to hear it.")
            }

            Section {
                Text("Open **Settings → Accessibility → Read & Speak → Voices → English**, pick a voice (Ava, Zoe, Evan, Nathan…) and download its **Premium** version. It shows up here when you come back.")
                if personalVoice == .notDetermined {
                    Button("Use my Personal Voice", systemImage: "person.wave.2") {
                        Task {
                            personalVoice = await AVSpeechSynthesizer.requestPersonalVoiceAuthorization()
                            voices = VoiceCoach.englishVoices
                        }
                    }
                }
            } header: {
                Text("Get better voices")
            }
        }
        .navigationTitle("Voice")
        .onAppear { voices = VoiceCoach.englishVoices }
        // Pick up voices downloaded in Settings while the app was in the background.
        .onChange(of: scenePhase) { if scenePhase == .active { voices = VoiceCoach.englishVoices } }
    }

    private func detail(_ voice: AVSpeechSynthesisVoice) -> String {
        let quality: String = if voice.voiceTraits.contains(.isPersonalVoice) {
            "Personal Voice"
        } else {
            switch voice.quality {
            case .premium: "Premium"
            case .enhanced: "Enhanced"
            default: "Basic"
            }
        }
        let language = Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language
        return "\(quality) · \(language)"
    }
}
