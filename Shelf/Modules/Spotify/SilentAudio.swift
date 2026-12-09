import AVFoundation

/// Keeps Shelf running in the background during a shuffle session by playing silence (the `audio` background mode),
/// mixed with other audio so Spotify keeps playing at full volume and stays the lock screen's Now Playing app.
///
/// Known clash (deferred on purpose): Run's `VoiceCoach` sets the shared audio session to duck others and deactivates it
/// after each cue. Used together, Spotify can stay ducked and this loop can stop. Fix later with one audio coordinator in Core.
@MainActor
final class SilentAudio {
    private var player: AVAudioPlayer?
    private var observer: NSObjectProtocol?

    var isRunning: Bool { player?.isPlaying == true }

    func start() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        if player == nil {
            player = try? AVAudioPlayer(data: Self.silence)
            player?.numberOfLoops = -1
        }
        player?.play()
        if observer == nil {
            // A phone call stops the loop; start it again when the interruption ends.
            observer = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: session, queue: .main
            ) { [weak self] note in
                let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue
                guard ended else { return }
                MainActor.assumeIsolated {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    self?.player?.play()
                }
            }
        }
    }

    func stop() {
        player?.stop()
        player = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// One second of 8 kHz 16-bit mono silence as a WAV file.
    static let silence: Data = {
        let sampleRate: UInt32 = 8000
        let dataSize = sampleRate * 2
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(sampleRate); append(sampleRate * 2); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }()
}
