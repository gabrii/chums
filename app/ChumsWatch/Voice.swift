import AVFoundation

/// The device's sound, shared with whatever else plays on it. A voice or the microphone takes it, which pauses the music;
/// when no one here needs it any more it goes back, and the music goes on where it stopped.
enum Sound {
    /// What happened to the music. In the background iOS doesn't let an app stop another one's: a podcast still pauses
    /// then, but music only gets quieter.
    enum Room: String { case quiet = "nothing was playing", paused = "paused what was playing", lowered = "lowered what was playing" }
    private static let users = NSHashTable<AnyObject>.weakObjects()

    static func record(_ who: AnyObject) throws {
        users.add(who)
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playAndRecord, mode: .default, options: [])
        try s.setActive(true)
    }
    @discardableResult static func speak(_ who: AnyObject) -> Room {
        users.add(who)
        let s = AVAudioSession.sharedInstance(), playing = s.isOtherAudioPlaying
        do {
            try s.setCategory(.playback, mode: .spokenAudio, options: [])
            try s.setActive(true)
            return playing ? .paused : .quiet
        } catch {
#if os(iOS)
            try? s.setCategory(.playback, mode: .default, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
            try? s.setActive(true)
#endif
            return playing ? .lowered : .quiet
        }
    }
    /// `keep`: someone else here takes it next, so the music doesn't come back for a moment in between.
    static func giveBack(_ who: AnyObject, keep: Bool = false) {
        guard users.contains(who) else { return }
        users.remove(who)
        if !keep && users.allObjects.isEmpty { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

#if os(iOS)
    /// Headphones (or a speaker) are connected over Bluetooth, and the sound goes there.
    static var onBluetooth: Bool {
        let s = AVAudioSession.sharedInstance()
        func now() -> Bool { s.currentRoute.outputs.contains { [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP].contains($0.portType) } }
        if now() || !users.allObjects.isEmpty { return now() }
        // an app that was just woken may not know its route until it has a session: one that leaves the music alone
        try? s.setCategory(.playback, mode: .default, options: .mixWithOthers)
        try? s.setActive(true)
        defer { try? s.setActive(false) }
        return now()
    }
#endif
}

/// Push-to-talk capture: 16 kHz mono AAC, the smallest file Whisper still reads well.
final class Recorder {
    private var recorder: AVAudioRecorder?
    /// Simulator captures (-fakeVoice YES): no microphone at all (the Simulator stalls seconds reopening it), just an
    /// empty clip as long as the hold; the stand-in hub doesn't listen to it.
    static var fake = false
    private var fakeClip: (url: URL, start: Date)?

    static func requestPermission() async -> Bool {
        await withCheckedContinuation { cont in
            AVAudioApplication.requestRecordPermission { cont.resume(returning: $0) }
        }
    }

    func start() throws {
        if Self.fake {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("utterance-\(UUID().uuidString).m4a")
            try Data().write(to: url); fakeClip = (url, Date()); return
        }
        var started = false
        defer { if !started { Sound.giveBack(self) } }
        try Sound.record(self)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("utterance-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        let r = try AVAudioRecorder(url: url, settings: settings)
        r.isMeteringEnabled = true
        guard r.record() else { throw NSError(domain: "Chums", code: 1) }
        started = true
        recorder = r
    }

    /// Voice level 0…1 from the input meter, for the character to pulse with.
    var level: Double? {
        guard let r = recorder, r.isRecording else { return nil }
        r.updateMeters()
        let db = Double(r.averagePower(forChannel: 0))            // −160 … 0 dBFS
        return min(1, max(0, (db + 50) / 40))
    }

    /// Returns the file and how long it ran; nil if nothing was recording.
    func stop() -> (url: URL, seconds: TimeInterval)? {
        if let f = fakeClip { fakeClip = nil; return (f.url, Date().timeIntervalSince(f.start)) }
        guard let r = recorder else { return nil }
        let seconds = r.currentTime
        r.stop()
        recorder = nil
        Sound.giveBack(self)                                     // the mic is off between holds
        return (r.url, seconds)
    }
}

/// Speaks replies through the device's speaker, or the headphones connected to it. Music or a podcast playing on the same
/// device pauses while it speaks and goes on afterwards: the sound is taken when a line starts, and given back once
/// there's nothing more to say.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    var onFinish: (() -> Void)?
    override init() { super.init(); synth.delegate = self }
    /// Another line is about to be read: the sound stays taken, so the music doesn't come back for a moment in between.
    var moreToSay: (() -> Bool)?
    /// What happened to the music for the line being read.
    private(set) var room = Sound.Room.quiet
    var seconds: Double? { player?.duration }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { DispatchQueue.main.async { self.finished() } }
    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) { DispatchQueue.main.async { self.finished() } }
    private func finished() {
        onFinish?()
        if moreToSay?() != true { giveBack() }
    }
    /// The sound goes back to what was playing before, which starts again where it stopped. Not while a line is being read.
    func giveBack() {
        guard player?.isPlaying != true, !synth.isSpeaking else { return }
        Sound.giveBack(self)
    }

    /// Plays a reply's voice rendered on the Mac; false if it can't, so the caller falls back to `speak`.
    func play(_ data: Data) -> Bool {
        room = Sound.speak(self)
        synth.stopSpeaking(at: .immediate); player?.stop()
        guard let p = try? AVAudioPlayer(data: data) else { return false }
        p.delegate = self; player = p
        return p.play()
    }

    func speak(_ text: String, voice id: String? = nil) {
        room = Sound.speak(self)
        let u = AVSpeechUtterance(string: text)
        u.voice = Self.voice(id ?? UserDefaults.standard.string(forKey: "watchVoice"))
        u.rate = 0.52
        synth.stopSpeaking(at: .immediate); player?.stop()
        synth.speak(u)
    }

    /// The watch voice chosen in Settings (Watch voice), else the system's US English one.
    static func voice(_ id: String?) -> AVSpeechSynthesisVoice? {
        id.flatMap { AVSpeechSynthesisVoice(identifier: $0) } ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    /// The English voices installed on the watch, best first (premium, enhanced, then default), novelty voices left out.
    static var englishVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
    }
    static func qualityName(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.quality { case .premium: return "Premium"; case .enhanced: return "Enhanced"; default: return "Default" }
    }

    /// `talking`: the microphone takes the sound next, and gives it back when you let go (Recorder).
    func stop(talking: Bool = false) {
        synth.stopSpeaking(at: .immediate); player?.stop(); player = nil
        Sound.giveBack(self, keep: talking)
    }
}
