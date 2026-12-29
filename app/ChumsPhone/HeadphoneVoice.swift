import AVFoundation
import UIKit
import WatchConnectivity

/// Reads replies to what you asked on the watch, when headphones are connected to the iPhone over Bluetooth. The watch
/// asks (PhoneVoice.swift), and iOS wakes the app for it, so it works with the iPhone locked in your pocket. What was
/// playing pauses or gets quieter meanwhile (Sound, in Voice.swift).
@MainActor
final class HeadphoneVoice: NSObject, WCSessionDelegate {
    static let shared = HeadphoneVoice()
    private let speaker = Speaker()
    /// Counts what was asked for: a voice still on its way when you hush isn't played.
    private var turn = 0

    /// At launch, before anything is on screen: iOS may have started the app only for a message.
    func setUp() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private struct Ask { let text: String?, path: String?, by: Double, hush: Bool }

    private func answer(_ a: Ask) async -> [String: Any] {
        if a.hush { turn += 1; speaker.stop(); return [:] }
        guard Sound.onBluetooth else { return ["headphones": false, "speaks": false] }
        guard let text = a.text else { return ["headphones": true] }
        turn += 1
        let mine = turn
        // time to fetch the voice; once it plays, the audio itself keeps the app going
        let task = UIApplication.shared.beginBackgroundTask(withName: "reply")
        defer { UIApplication.shared.endBackgroundTask(task) }
        var clip: Data?
        if let p = a.path { clip = await WidgetHub.speech(p) }
        // too late: the watch is reading it by now
        guard mine == turn, Date().timeIntervalSince1970 < a.by else { return ["headphones": true, "speaks": false] }
        if let clip, speaker.play(clip) { return ["headphones": true, "speaks": true, "seconds": speaker.seconds ?? 0, "how": speaker.room.rawValue] }
        speaker.speak(text)
        return ["headphones": true, "speaks": true, "seconds": 1 + Double(text.count) / 15, "how": speaker.room.rawValue]
    }

    private nonisolated static func read(_ m: [String: Any]) -> Ask {
        Ask(text: m["speak"] as? String, path: m["path"] as? String, by: m["by"] as? Double ?? 0, hush: m["hush"] != nil)
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let a = Self.read(message)
        Task { @MainActor in replyHandler(await self.answer(a)) }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let a = Self.read(message)
        Task { @MainActor in _ = await self.answer(a) }
    }
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }        // you paired another watch
}
