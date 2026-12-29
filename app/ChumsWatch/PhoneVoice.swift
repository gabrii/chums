import Foundation
import WatchConnectivity

/// Replies through your headphones, when they're connected to the iPhone: the watch hands the line to the iPhone app
/// (HeadphoneVoice.swift), which iOS wakes for it even in your pocket. When it can't (no headphones, the iPhone out of
/// reach, too slow), the watch reads the line itself.
@MainActor
final class PhoneVoice: NSObject, WCSessionDelegate {
    static let shared = PhoneVoice()
    /// How long the line is, what happened to the music, and how long the answer took.
    struct Answer { let seconds: Double, how: String, took: Double }
    /// What the iPhone said last; nil when it hasn't said.
    private var headphones: Bool?
    private var until = Date.distantPast
    /// Why the watch read the last line itself, for the event log; nil: no headphones, the usual case.
    private(set) var why: String?
    /// The iPhone starts a line within this many seconds, or not at all, and its answer may take `link` more: then the
    /// watch reads it. With headphones there when you started talking, it's worth waiting longer.
    private var patience: Double { headphones == true ? 5 : 2.5 }
    private static let link = 1.5

    func setUp() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// You started talking, so a reply will come: find out now, and the reply needn't wait to know.
    func ask() { Task { if let r = await send(["ask": true], within: 5) { headphones = r["headphones"] as? Bool } } }

    /// The iPhone reads the line; nil when the watch should. `path`: the voice the Mac rendered.
    func speak(_ text: String, path: String?) async -> Answer? {
        // no headphones a moment ago: the watch doesn't wait to hear it again, but asks for the next time
        why = nil
        if headphones == false { ask(); return nil }
        let asked = Date()
        var m: [String: Any] = ["speak": text, "by": asked.timeIntervalSince1970 + patience]
        if let path { m["path"] = path }
        guard let r = await send(m, within: patience + Self.link) else { hush(always: true); return nil }
        headphones = r["headphones"] as? Bool
        guard r["speaks"] as? Bool == true, let s = r["seconds"] as? Double else {
            if headphones == true { why = "the iPhone was too slow" }
            return nil
        }
        until = Date() + s
        return Answer(seconds: s, how: r["how"] as? String ?? "", took: Date().timeIntervalSince(asked))
    }

    /// You talk, or the line is over for another reason: the iPhone stops too.
    func hush(always: Bool = false) {
        guard always || Date() < until, WCSession.default.isReachable else { return }
        until = .distantPast
        WCSession.default.sendMessage(["hush": true], replyHandler: nil, errorHandler: nil)
    }

    private final class Once { var done = false }
    private func send(_ m: [String: Any], within seconds: Double) async -> [String: Any]? {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { why = "no link to the iPhone yet"; return nil }
        guard WCSession.default.isCompanionAppInstalled else { why = "Chums isn't on the iPhone"; return nil }
        guard WCSession.default.isReachable else { why = "the iPhone is out of reach"; return nil }
        return await withCheckedContinuation { c in
            let once = Once()
            let end: ([String: Any]?, String?) -> Void = { r, no in
                DispatchQueue.main.async { if !once.done { once.done = true; if let no { self.why = no }; c.resume(returning: r) } }
            }
            WCSession.default.sendMessage(m, replyHandler: { end($0, nil) }, errorHandler: { end(nil, "the message failed: \($0.localizedDescription)") })
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { end(nil, "the iPhone didn't answer in \(Int(seconds.rounded())) s") }
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
}
