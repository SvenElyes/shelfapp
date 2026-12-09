import AVFoundation

/// Speaks cues through whatever is playing audio (your AirPods), ducking music while it talks.
@MainActor
final class VoiceCoach: NSObject {
    /// UserDefaults key for the voice picked in `VoicePickerView`.
    static let voiceKey = "run.voice"

    /// English voices on this phone, best sounding first (Personal Voice, Premium, Enhanced, then basic).
    /// Novelty voices (Bells, Bubbles, …) are left out.
    static var englishVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { rank($0) != rank($1) ? rank($0) > rank($1) : $0.name < $1.name }
    }

    /// The picked voice, or else the best one installed.
    static var chosenVoice: AVSpeechSynthesisVoice? {
        if let id = UserDefaults.standard.string(forKey: voiceKey), let voice = AVSpeechSynthesisVoice(identifier: id) {
            return voice
        }
        return englishVoices.first ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    private static func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
        voice.voiceTraits.contains(.isPersonalVoice) ? 10 : voice.quality.rawValue
    }

    var voice: AVSpeechSynthesisVoice?
    private let synthesizer = AVSpeechSynthesizer()
    /// Utterances queued but not yet finished or cancelled. `isSpeaking` is unreliable inside the delegate callbacks.
    private var pending = 0

    init(voice: AVSpeechSynthesisVoice? = VoiceCoach.chosenVoice) {
        self.voice = voice
        super.init()
        synthesizer.delegate = self
        try? AVAudioSession.sharedInstance().setCategory(
            .playback, mode: .voicePrompt,
            options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers]
        )
    }

    /// Queues `text`, or with `interrupting` cuts off whatever is being said first.
    func say(_ text: String, interrupting: Bool = false) {
        if interrupting { synthesizer.stopSpeaking(at: .word) }
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        pending += 1
        synthesizer.speak(utterance)
    }

    /// Hands full volume back to the music once the queue is empty. Deactivating fails with "busy" while the synthesizer's
    /// audio is still winding down, which left music ducked until a later cue, so retry until it goes through.
    private func utteranceEnded() {
        pending = max(0, pending - 1)
        Task { @MainActor in
            for _ in 0..<20 {
                guard pending == 0 else { return }
                do {
                    try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                    return
                } catch {
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
        }
    }

    /// Speaks only if nothing else is being said, so stale cues don't pile up.
    @discardableResult
    func sayIfQuiet(_ text: String) -> Bool {
        guard !synthesizer.isSpeaking else { return false }
        say(text)
        return true
    }
}

extension VoiceCoach: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.utteranceEnded() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.utteranceEnded() }
    }
}
